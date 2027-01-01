import AVFoundation
import CryptoKit
import Observation
import PDFKit
import SwiftUI
import UniformTypeIdentifiers
import XCTest

@testable import MarginGraph

private typealias Document = MarginGraph.Document

final class StudyTests: XCTestCase {
  @MainActor func testShortcutCaptureAndDelivery() throws {
    let store = Store()
    let db = try Database(inMemory: true)
    store.db = db
    let start = ContinuousClock.now
    let id = try store.captureThought("潮汐\n#river")
    XCTAssertLessThan(start.duration(to: .now), .seconds(1))
    let captured = try XCTUnwrap(db.getZettelNote(id: id))
    XCTAssertEqual(captured.kind, .fleeting)
    XCTAssertEqual(captured.body, "潮汐\n#river")
    XCTAssertEqual(store.capturedThought, id)
    XCTAssertThrowsError(try store.captureThought("\n\t"))
    store.busy = true
    XCTAssertThrowsError(try store.captureThought("Wrong library"))
    XCTAssertEqual(try db.allZettelNotes().count, 1)
    store.route(.search("河"))
    XCTAssertEqual(store.shortcut?.destination, .search("河"))
    XCTAssertEqual(store.shortcut?.library, store.library.id)
    let first = store.shortcut
    store.route(.search("河"))
    XCTAssertNotEqual(first?.id, store.shortcut?.id)
    store.db = nil
    store.route(.due)
    XCTAssertNil(store.shortcut?.library)
    XCTAssertEqual(store.shortcut?.destination, .due)
  }

  @MainActor func testPencilToolPreferences() throws {
    let pages = Pages()
    let ink = InkSession(pages: pages, tool: .marker)
    ink.pencil(.switchEraser)
    XCTAssertEqual(ink.tool, .erase)
    ink.pencil(.switchEraser)
    XCTAssertEqual(ink.tool, .marker)
    ink.select(.pen)
    ink.pencil(.switchPrevious)
    XCTAssertEqual(ink.tool, .marker)
    ink.pencil(.ignore)
    XCTAssertEqual(ink.tool, .marker)
    ink.pencil(.showColorPalette)
    XCTAssertFalse(ink.showsPalette)
    if #available(iOS 17.5, *) {
      ink.pencil(.showContextualPalette)
      XCTAssertTrue(ink.showsPalette)
      ink.pencil(.runSystemShortcut)
      XCTAssertEqual(ink.tool, .marker)
    }
    ink.saving = true
    ink.pencil(.switchEraser)
    XCTAssertEqual(ink.tool, .marker)
    XCTAssertFalse(ink.hasChanges)
  }

  @MainActor func testInlineCompletionKeyboard() async throws {
    let scene = try XCTUnwrap(UIApplication.shared.connectedScenes.compactMap { $0 as? UIWindowScene }.first)
    let previous = scene.keyWindow
    let window = UIWindow(windowScene: scene)
    defer { window.isHidden = true; previous?.makeKey() }
    let database = try Database(inMemory: true)
    let note = ZettelNote(kind: .permanent, title: "Seasons shape the migration of swallows", tags: ["wiki", "winter"])
    try database.saveZettelNote(note)
    let completion = InlineCompletion()
    let field = CompletionTextView()
    field.completion = completion
    field.database = database
    field.owner = UUID()
    let controller = UIViewController()
    controller.view = field
    window.rootViewController = controller
    window.makeKeyAndVisible()
    XCTAssertTrue(field.becomeFirstResponder())
    func type(_ text: String) async throws {
      for character in text {
        field.insertText(String(character))
        field.updateSuggestions()
      }
      let deadline = ContinuousClock.now + .seconds(3)
      while completion.choices.isEmpty, ContinuousClock.now < deadline {
        try await Task.sleep(for: .milliseconds(10))
      }
      XCTAssertFalse(completion.choices.isEmpty)
    }
    func press(_ key: String) throws {
      let command = try XCTUnwrap(field.keyCommands?.first { $0.input == key && $0.modifierFlags == [] })
      XCTAssertTrue(command.wantsPriorityOverSystemBehavior)
      XCTAssertTrue(UIApplication.shared.sendAction(try XCTUnwrap(command.action), to: field, from: command, for: nil))
    }
    try await type("📝 [[Seas")
    try press(UIKeyCommand.inputEscape)
    XCTAssertEqual(field.text, "📝 [[Seas")
    XCTAssertTrue(completion.choices.isEmpty)
    try await type("on")
    try press("\t")
    let link = ZettelLinkSyntax.orgLink(id: note.id, label: note.title)
    XCTAssertEqual(field.text, "📝 " + link)
    try await type(" #wi")
    try press(UIKeyCommand.inputDownArrow)
    XCTAssertEqual(completion.selected, 1)
    try press(UIKeyCommand.inputUpArrow)
    XCTAssertEqual(completion.selected, 0)
    try press("\r")
    XCTAssertEqual(field.text, "📝 " + link + " #wiki")
    XCTAssertTrue(field.isFirstResponder)
    field.insertText("\n")
    XCTAssertTrue(field.text.hasSuffix("#wiki\n"))
  }

  @MainActor func testLiveScrollPageUpdateUsesObservationWithoutNotebookBroadcast() async throws {
    @MainActor final class Counter { var value = 0 }
    let db = try Database(inMemory: true)
    let book = try await library.importSource(samplePDF(), db: db)
    for notebook in [true, false] {
      let pages = Pages(notebookHistory: notebook)
      let host = ReaderPDFHost(pages.view)
      host.frame = CGRect(x: 0, y: 0, width: 375, height: 400)
      host.layoutIfNeeded()
      pages.show(book, library: library, cards: [])
      pages.view.layoutDocumentView()
      pages.view.layoutIfNeeded()
      let scroll = try XCTUnwrap(pages.view.documentView?.enclosingScroll)
      XCTAssertEqual(pages.page, 0)

      var broadUpdates = 0
      let observer = pages.objectWillChange.sink { broadUpdates += 1 }
      defer { observer.cancel() }
      let observed = Counter()
      func watchNextChange() {
        withObservationTracking { _ = pages.page } onChange: {
          MainActor.assumeIsolated { observed.value += 1 }
        }
      }
      watchNextChange()
      scroll.contentOffset = CGPoint(x: 0, y: scroll.contentSize.height - scroll.bounds.height)
      XCTAssertEqual(pages.page, 1)
      XCTAssertEqual(observed.value, 1)
      XCTAssertEqual(broadUpdates, notebook ? 0 : 1)

      watchNextChange()
      XCTAssertTrue(pages.syncVisiblePage())
      XCTAssertEqual(observed.value, 1)
      XCTAssertEqual(broadUpdates, notebook ? 0 : 1)
      pages.go(0)
      XCTAssertEqual(pages.page, 0)
      XCTAssertEqual(observed.value, 2)
      XCTAssertGreaterThan(broadUpdates, notebook ? 0 : 1)
    }
  }

  @MainActor func testMapPresentationCoalescesPageUpdatesAndFinishesEachTapOnce() async throws {
    let pages = Pages()
    let position = MapScrollPosition()
    let first = UUID(), next = UUID()
    var selected: [UUID] = []
    var updates = 0
    let observation = pages.objectWillChange.sink { updates += 1 }
    defer { observation.cancel() }
    pages.presentMapCard(first, on: position) { selected.append(first) }
    pages.page = 110
    pages.page = 111
    XCTAssertEqual(pages.page, 111)
    XCTAssertEqual(position.presentingCard, first)
    XCTAssertEqual(updates, 0)
    pages.presentMapCard(next, on: position) { selected.append(next) }
    XCTAssertEqual(position.presentingCard, next)
    XCTAssertEqual(selected, [first])
    XCTAssertEqual(updates, 1)
    pages.page = 322
    position.finishPresentation()
    position.finishPresentation()
    XCTAssertNil(position.presentingCard)
    XCTAssertEqual(updates, 2)
    pages.page = 323
    XCTAssertEqual(updates, 3)
    pages.page = 323
    XCTAssertEqual(updates, 3, "A duplicate page callback should leave the split reader alone")
    XCTAssertEqual(selected, [first, next])
    pages.presentMapCard(first, on: position) { selected.append(first) }
    let deadline = ContinuousClock.now + .seconds(2)
    while position.presentingCard != nil && ContinuousClock.now < deadline {
      try await Task.sleep(for: .milliseconds(10))
    }
    XCTAssertEqual(selected, [first, next, first])
    XCTAssertNil(position.presentingCard)
  }

  func testMapProjectionReusesOnlyUnchangedLayoutInputs() throws {
    let cache = MobileMapProjection.Cache()
    var root = NoteCard(topicId: UUID(), title: "Parent")
    var child = NoteCard(topicId: root.topicId, title: "Child")
    child.groupNoteId = root.id
    func layout(_ matches: Set<UUID> = [], freeform: Bool = false, extra: [UUID: CGFloat] = [:]) -> MobileMapProjection {
      cache.resolve([root, child], matches: matches, freeform: freeform, extra: extra)
    }
    let plain = layout()
    XCTAssertTrue(plain === layout())
    let height = try XCTUnwrap(plain.placement.tree.frames[child.id]).height
    let dock = layout(extra: [child.id: 44])
    XCTAssertEqual(try XCTUnwrap(dock.placement.tree.frames[child.id]).height, height + 44, accuracy: 0.01)
    XCTAssertFalse(dock === layout(extra: [root.id: 44]))
    let restored = layout()
    child.title = "Updated by sync"
    XCTAssertFalse(restored === layout())
    XCTAssertEqual(layout().visible.last?.title, child.title)
    root.isFolded = true
    XCTAssertFalse(layout().placement.tree.visibleCardIDs.contains(child.id))
    let found = layout([child.id])
    XCTAssertTrue(found.placement.tree.visibleCardIDs.contains(child.id))
    XCTAssertFalse(found === layout([child.id], freeform: true))
  }

  @MainActor func testCardFeedbackDrawsImmediatelyInScrollCoordinatesAndClearsOnSelection() throws {
    let scroll = UIScrollView(frame: CGRect(x: 0, y: 0, width: 390, height: 700))
    scroll.contentSize = CGSize(width: 2000, height: 3000)
    scroll.contentOffset = CGPoint(x: 100, y: 200)
    let paper = MapPaperOrigin.PaperView(frame: CGRect(x: 50, y: 75, width: 1500, height: 2500))
    scroll.addSubview(paper)
    let feedback = paper.feedback
    XCTAssertFalse(feedback.canPrevent(scroll.panGestureRecognizer))
    XCTAssertFalse(feedback.cancelsTouchesInView)
    XCTAssertFalse(feedback.delaysTouchesEnded)
    let original = scroll.layer.sublayers?.count ?? 0
    for scale in [0.34, 0.85, 1.5] as [CGFloat] {
      let rect = CGRect(x: 110, y: 150, width: 320 * scale, height: 240 * scale)
      let hit = MapTouchFeedback.Hit(id: UUID(), frame: rect, scale: scale)
      feedback.show(hit, in: scroll, from: paper, timestamp: CACurrentMediaTime())
      let ring = try XCTUnwrap(scroll.layer.sublayers?.last as? CAShapeLayer)
      XCTAssertEqual(ring.frame.minX, rect.minX + 50, accuracy: 0.001)
      XCTAssertEqual(ring.frame.minY, rect.minY + 75, accuracy: 0.001)
      XCTAssertEqual(ring.frame.width, rect.width, accuracy: 0.001)
      XCTAssertEqual(ring.frame.height, rect.height, accuracy: 0.001)
      XCTAssertNotNil(ring.path)
      XCTAssertNotNil(ring.lineDashPattern)
      XCTAssertFalse(ring.isHidden)
      XCTAssertGreaterThanOrEqual(ring.lineWidth, 1)
      paper.selection = hit.id
      XCTAssertNil(ring.superlayer)
      XCTAssertEqual(scroll.layer.sublayers?.count, original)
    }
  }

  @MainActor func testShelfBottomBarFitsEveryCaptionIncludingTheSelectedTab() {
    for width: CGFloat in [320, 375, 393, 430, 600, 651] {
      let tabs = MainNavigationTab.allCases
      XCTAssertEqual(tabs.map(\.rawValue), ["Document", "Study", "Notes", "Review", "Reference"])
      let slots = tabs.map { Shelf.tabWidth($0, width: width) }
      XCTAssertEqual(slots.reduce(88, +), width, accuracy: 0.01)
      XCTAssertTrue(slots.allSatisfy { $0 >= 44 })
      if width >= 375 { XCTAssertEqual(Shelf.bottomBarCaption(width: width, preferred: 10), 10) }
      let size = Shelf.bottomBarCaption(width: width, preferred: 32)
      XCTAssertGreaterThanOrEqual(size, width >= 375 ? 10 : 8.5)
      if width >= 375 { XCTAssertGreaterThan(size, 10) }
      let font = UIFont.systemFont(ofSize: size, weight: .bold)
      for tab in tabs {
        XCTAssertLessThanOrEqual((tab.rawValue as NSString).size(withAttributes: [.font: font]).width, Shelf.tabWidth(tab, width: width) - 4)
      }
    }
  }

  func testLibraryAliasEditorUsesMacWidthAndKeepsBadgesClear() {
    let controls = CGSize(width: 128, height: 46)
    for status in [CGSize.zero, CGSize(width: 72, height: 16), CGSize(width: 134, height: 16)] {
      for width in stride(from: CGFloat(198), through: 514, by: 0.5) {
        let row = LibraryAliasLayout.Frames(width: width, controls: controls, status: status)
        let fits = width >= 220 + 6 + controls.width + (status.width == 0 ? 0 : status.width + 8)
        XCTAssertEqual(row.field.width, fits ? 220 : width)
        XCTAssertEqual(row.buttons.minX, fits ? 226 : 0)
        XCTAssertEqual(row.buttons.minY, fits ? 0 : 52)
        XCTAssertEqual(row.badges.maxX, width)
        XCTAssertLessThanOrEqual(row.buttons.maxX, width)
        XCTAssertGreaterThanOrEqual(row.badges.minX, 0)
        if status.width > 0 {
          XCTAssertFalse(row.badges.intersects(row.field))
          XCTAssertFalse(row.badges.intersects(row.buttons))
        }
      }
    }
  }

  func testNotebookToolbarUsesComfortableTouchTargets() {
    XCTAssertEqual(NotebookToolbarLayout.barHeight, 48)
    for pane in stride(from: CGFloat(320), through: 900, by: 0.5) {
      let row = NotebookToolbarLayout(pane: pane, slots: 9, study: true)
      XCTAssertEqual(row.inset, NotebookToolbarLayout.compactInset)
      XCTAssertEqual(row.width, min(44, (pane - 12) / 9), accuracy: 0.001)
      XCTAssertLessThanOrEqual(row.width * 9, row.available + 0.001)
    }
    // Wide iPad landscape document-only fits every tool un-folded at 44 pt.
    let wideDoc = PDFToolLayout(available: 1121, split: false, reflow: true)
    XCTAssertFalse(wideDoc.foldsAny)
    XCTAssertEqual(wideDoc.width, 44)
    XCTAssertEqual(wideDoc.utility, 44)

    // iPad mini landscape split (554 pt) folds markup & reading utilities to keep 44 pt targets.
    let miniLandscapeSplit = PDFToolLayout(available: 554, split: true, reflow: true)
    XCTAssertTrue(miniLandscapeSplit.foldUtilities)
    XCTAssertTrue(miniLandscapeSplit.foldMarkup)
    XCTAssertFalse(miniLandscapeSplit.foldExcerpt)
    XCTAssertEqual(miniLandscapeSplit.width, 44)

    // iPad mini portrait split (360 pt) folds excerpt, markup & reading utilities to keep 44 pt targets.
    let miniPortraitSplit = PDFToolLayout(available: 360, split: true, reflow: true)
    XCTAssertTrue(miniPortraitSplit.foldExcerpt)
    XCTAssertFalse(miniPortraitSplit.foldFind)
    XCTAssertEqual(miniPortraitSplit.width, 44)

    // iPhone 16 portrait document-only (381 pt) folds Find into Reading Tools and stays >= 38 pt.
    let phonePortrait = PDFToolLayout(available: 381, split: false, reflow: true)
    XCTAssertTrue(phonePortrait.foldFind)
    XCTAssertFalse(phonePortrait.foldText)
    XCTAssertGreaterThanOrEqual(phonePortrait.width, 38)
  }

  func testAnnotationToolsFoldIntoGroupsAndFitTheReader() {
    let collapsed = PDFToolLayout(available: 0, split: true, reflow: false)
    XCTAssertEqual(collapsed.width, 0)
    for available in stride(from: CGFloat(308), through: 1366, by: 1) {
      for split in [true, false] {
        for reflow in [true, false] {
          let row = PDFToolLayout(available: available, split: split, reflow: reflow)
          let navSlots: CGFloat = split ? 0 : 3
          let toolSlots: CGFloat =
            if !row.foldMarkup { 10 }
            else if !row.foldExcerpt { 7 }
            else if !row.foldText { 4 }
            else { 3 }
          let rightSlots: CGFloat =
            if !row.foldUtilities { (reflow ? 8 : 7) + 0.7 }
            else if !row.foldFind { 4 }
            else { 3 }
          let used = (navSlots + toolSlots + rightSlots) * row.width + row.divider
          XCTAssertLessThanOrEqual(used, available + 0.001)
          XCTAssertLessThanOrEqual(row.width, PDFToolLayout.idealButtonWidth + 0.001)
          if available >= 380 {
            XCTAssertGreaterThanOrEqual(row.width, PDFToolLayout.minimumButtonWidth)
          } else {
            XCTAssertGreaterThanOrEqual(row.width, 34)
          }
          // Folding is strictly nested.
          if row.foldText { XCTAssertTrue(row.foldFind) }
          if row.foldFind { XCTAssertTrue(row.foldExcerpt) }
          if row.foldExcerpt { XCTAssertTrue(row.foldMarkup) }
          if row.foldMarkup { XCTAssertTrue(row.foldUtilities) }
          XCTAssertEqual(row.showsPageNumbers, !row.foldUtilities)
        }
      }
    }
  }

  func testCropDragMovesResizesAndClipsAtPageEdges() {
    let size = CGSize(width: 300, height: 500)
    func drag(_ rect: CGRect, _ x: CGFloat, _ y: CGFloat, _ u: CGFloat, _ v: CGFloat) -> CGRect {
      CropDrag.selection(from: rect, start: CGPoint(x: x, y: y), end: CGPoint(x: u, y: v), size: size)
    }
    let initial = drag(.zero, 225, 375, 75, 125)
    XCTAssertEqual(initial, CGRect(x: 0.25, y: 0.25, width: 0.5, height: 0.5))
    XCTAssertEqual(drag(initial, 150, 250, 300, 600), CGRect(x: 0.5, y: 0.5, width: 0.5, height: 0.5))
    XCTAssertEqual(drag(initial, 90, 130, 15, 5), CGRect(x: 0, y: 0, width: 0.75, height: 0.75))
    XCTAssertEqual(drag(initial, 225, 375, 0, 0), CGRect(x: 0, y: 0, width: 0.25, height: 0.25))
    XCTAssertEqual(drag(initial, 0, 0, 400, 800), CropDrag.page)
    XCTAssertEqual(drag(CropDrag.page, 0, 500, 75, 375), CGRect(x: 0.25, y: 0, width: 0.75, height: 0.75))
  }

  @MainActor func testCaptureDragFollowsActiveReaderAndLeavesNavigationIntact() throws {
    let pdf = NotebookPDFView()
    let host = ReaderPDFHost(pdf)
    let existing = pdf.gestureRecognizers ?? []
    let overlay = host.captureOverlay
    XCTAssertTrue(overlay.isHidden)
    overlay.save = { _ in XCTFail("A tool change should not save a card") }
    let added = (pdf.gestureRecognizers ?? []).filter { !existing.contains($0) }
    XCTAssertEqual(added.count, 1)
    let drag = try XCTUnwrap(added.first as? UIPanGestureRecognizer)
    XCTAssertEqual(drag.maximumNumberOfTouches, 1)
    XCTAssertFalse(overlay.isUserInteractionEnabled)
    overlay.save = { _ in }
    XCTAssertTrue(drag.view === pdf)
    overlay.save = nil
    XCTAssertTrue(overlay.isHidden)
    XCTAssertNil(drag.view)
    XCTAssertEqual(pdf.gestureRecognizers ?? [], existing)
  }

  func testDocumentTabLayoutFitsThePaneAndRestoresFullControls() {
    for width in stride(from: CGFloat(320), through: 900, by: 0.5) {
      for count in [1, 2, 8] {
        let layout = DocumentTabLayout(width: width, count: count)
        let close: CGFloat = count > 1 ? 44 : 0
        let actions: CGFloat = count > 1 ? 88 : 44
        let tab = layout.labelLimit + close
        let content = count == 2 ? 2 * tab + DocumentTabLayout.spacing : tab
        XCTAssertGreaterThanOrEqual(layout.labelLimit, 44)
        XCTAssertLessThanOrEqual(content + actions + layout.manageWidth + 2 * layout.inset, width)
      }
    }
    let narrow = DocumentTabLayout(width: 320, count: 2)
    XCTAssertTrue(narrow.compact)
    XCTAssertFalse(narrow.showsFormat)
    let wide = DocumentTabLayout(width: 565, count: 2)
    XCTAssertFalse(wide.compact)
    XCTAssertTrue(wide.showsFormat)
    XCTAssertGreaterThan(wide.labelLimit, narrow.labelLimit)
  }

  @MainActor func testNotebookViewportSharesMacCoordinatesAndHonorsDocumentPrecedence() throws {
    let db = try Database(inMemory: true)
    let book = Document(title: "A", filePath: "/A.pdf", md5: "first", totalPages: 1)
    let topic = Topic(title: "Study", bookMD5List: [book.md5])
    try db.insertDocument(book)
    try db.insertTopic(topic)
    let inset = CGPoint(x: 250, y: 150)
    let origin = CGPoint(x: -300, y: -90)
    let saved = MapViewportLocation(origin: origin, scale: 1.2, inset: inset)
    XCTAssertEqual(saved.pan, CGPoint(x: 0, y: 90))
    XCTAssertEqual(saved.paperOrigin(inset: inset), origin)
    func open(_ document: Document?) throws -> NotebookMapViewport {
      NotebookMapViewport(topic: try XCTUnwrap(db.getTopic(id: topic.id)), document: document, db: db) {
        XCTFail(String(describing: $0))
      }
    }
    let session = try open(book)
    XCTAssertNil(session.location)
    session.record(saved)
    session.close()
    let newPosition = MapViewportLocation(origin: .zero, scale: 2, inset: .zero)
    session.record(newPosition)
    XCTAssertEqual(session.location, saved)
    XCTAssertEqual(try open(nil).location, saved)
    let topicOnly = try open(nil)
    topicOnly.record(newPosition)
    topicOnly.close()
    XCTAssertEqual(try open(nil).location, newPosition)
    XCTAssertEqual(try open(db.getDocument(id: book.id)).location, saved)
    XCTAssertNil(MapViewportLocation(x: .infinity, y: 0, zoom: 1))
    XCTAssertNil(MapViewportLocation(x: 0, y: 0, zoom: 0))
  }

  @MainActor func testModifiedWheelStaysAtPointerInHostedMap() async throws {
    struct Notebook: View {
      let position: MapScrollPosition
      let card: NoteCard
      @State private var zoom: CGFloat = 1
      var body: some View {
        Study(position: position, cards: [card], links: [], map: true, selected: .constant(card.id), matchIDs: [],
              search: MapSearch(), select: { _ in }, toolbarID: .constant(nil), edits: nil, fold: { _ in },
              zoom: $zoom, overviewExpanded: .constant(false), outlineFilter: .constant(OutlineFilter()))
      }
    }
    final class ScrollEvent: UIEvent {
      var flags: UIKeyModifierFlags = []
      override var type: EventType { .scroll }
      override var modifierFlags: UIKeyModifierFlags { flags }
    }
    final class Wheel: UIPanGestureRecognizer {
      var phase = UIGestureRecognizer.State.began
      var point = CGPoint.zero
      private var delta = CGPoint.zero
      override func translation(in view: UIView?) -> CGPoint { delta }
      override func setTranslation(_ translation: CGPoint, in view: UIView?) { delta = translation }
      override var state: UIGestureRecognizer.State {
        get { phase }
        set { phase = newValue }
      }
      override func location(in view: UIView?) -> CGPoint { point }
    }
    func findPaper(in view: UIView) -> MapPaperOrigin.PaperView? {
      (view as? MapPaperOrigin.PaperView) ?? view.subviews.lazy.compactMap { findPaper(in: $0) }.first
    }
    let scene = try XCTUnwrap(UIApplication.shared.connectedScenes.compactMap { $0 as? UIWindowScene }.first)
    let previous = scene.keyWindow
    let window = UIWindow(windowScene: scene)
    defer { window.isHidden = true; previous?.makeKey() }
    let position = MapScrollPosition()
    let notebook = Notebook(position: position, card: NoteCard(topicId: UUID(), title: "Field notes"))
    window.rootViewController = UIHostingController(rootView: notebook.environmentObject(Store()))
    window.makeKeyAndVisible()
    func settle() async throws {
      window.layoutIfNeeded()
      try await Task.sleep(for: .milliseconds(100))
      window.layoutIfNeeded()
    }
    try await settle()
    let paper = try XCTUnwrap(findPaper(in: window))
    let scroll = try XCTUnwrap(paper.enclosingScroll)
    let installed = try XCTUnwrap(scroll.gestureRecognizers?.compactMap { $0 as? UIPanGestureRecognizer }.first { $0.delegate === paper })
    XCTAssertEqual(installed.allowedScrollTypesMask, .all)
    XCTAssertEqual(installed.allowedTouchTypes, [])
    let event = ScrollEvent()
    XCTAssertFalse(paper.gestureRecognizer(installed, shouldReceive: event))
    event.flags = .command
    XCTAssertTrue(paper.gestureRecognizer(installed, shouldReceive: event))
    let wheel = Wheel()
    scroll.addGestureRecognizer(wheel)
    let cursor = CGPoint(x: scroll.bounds.midX - 26, y: scroll.bounds.midY + 19)
    let screenPoint = scroll.convert(cursor, to: window)
    let mapPoint = paper.convert(screenPoint, from: window)
    func send(_ phase: UIGestureRecognizer.State, delta: CGFloat) {
      wheel.phase = phase
      wheel.point = scroll.convert(screenPoint, from: window)
      wheel.setTranslation(CGPoint(x: 0, y: delta), in: scroll)
      paper.scrolled(wheel)
    }
    func checkAnchor(scale: CGFloat) {
      XCTAssertEqual(position.scale, scale, accuracy: 0.001)
      let rendered = paper.convert(CGPoint(x: mapPoint.x * position.scale, y: mapPoint.y * position.scale), to: window)
      XCTAssertEqual(rendered.x, screenPoint.x, accuracy: 2)
      XCTAssertEqual(rendered.y, screenPoint.y, accuracy: 2)
    }
    send(.began, delta: 25)
    try await settle()
    send(.changed, delta: 25)
    try await settle()
    send(.ended, delta: 0)
    try await settle()
    checkAnchor(scale: 1.44)
    // A discrete wheel can finish its tick within a single display frame.
    send(.began, delta: 0)
    send(.ended, delta: -25)
    try await settle()
    checkAnchor(scale: 1.44 * 0.8)
  }

  // XCTest's typeKey(.escape) can leave the iOS 18.1 simulator unchanged.
  // Dispatch the registered command through UIKit with the menu open.
  @MainActor func testWindowLibraryMenuOwnsEscapeUntilDismissed() throws {
    let scene = try XCTUnwrap(UIApplication.shared.connectedScenes.compactMap { $0 as? UIWindowScene }.first)
    let previous = scene.keyWindow
    let window = UIWindow(windowScene: scene)
    defer { window.isHidden = true; previous?.makeKey() }
    let controller = UIViewController()
    window.rootViewController = controller
    window.makeKeyAndVisible()
    let host = LibraryKeys.Host()
    var closed = false
    host.action = { _ in XCTFail("File command while the menu was open") }
    controller.view.addSubview(host)
    func registered(_ input: String) -> UIKeyCommand? {
      controller.keyCommands?.first { $0.input == input }
    }
    XCTAssertNotNil(registered("l"))
    XCTAssertNil(registered(UIKeyCommand.inputEscape))
    host.action = nil
    host.dismissMenu = { closed = true }
    host.updateCommands()
    XCTAssertNil(registered("l"))
    let escape = try XCTUnwrap(registered(UIKeyCommand.inputEscape))
    XCTAssertTrue(escape.modifierFlags.isEmpty)
    XCTAssertTrue(escape.wantsPriorityOverSystemBehavior)
    XCTAssertTrue(UIApplication.shared.sendAction(try XCTUnwrap(escape.action), to: window, from: escape, for: nil))
    XCTAssertTrue(closed)
    host.dismissMenu = nil
    host.action = { _ in }
    host.updateCommands()
    XCTAssertNotNil(registered("l"))
    XCTAssertNil(registered(UIKeyCommand.inputEscape))
    host.removeFromSuperview()
    XCTAssertNil(registered("l"))
  }

  @MainActor func testNotesActionsRegisterWindowEscape() async throws {
    let scene = try XCTUnwrap(UIApplication.shared.connectedScenes.compactMap { $0 as? UIWindowScene }.first)
    let previous = scene.keyWindow
    let window = UIWindow(windowScene: scene)
    defer { window.isHidden = true; previous?.makeKey() }
    let store = try ZettelWorkspaceStore(database: Database(inMemory: true), media: MediaStorage(library: Library(id: UUID())))
    let note = try store.capture("Temporary keyboard fixture")
    store.show(.existing(note))
    let view = ZettelWorkspace(store: store, isSearchPresented: .constant(false), searchQuery: .constant(""),
                               openCard: { _ in }, pick: { _ in })
      .backgroundPreferenceValue(WorkspaceDismissal.self) { dismiss in
        LibraryKeys(enabled: true, dismissMenu: dismiss) { _ in XCTFail("Unexpected file action") }
      }
    let controller = UIHostingController(rootView: view)
    window.rootViewController = controller
    window.makeKeyAndVisible()
    store.showingActions = true
    func escape() -> UIKeyCommand? {
      controller.keyCommands?.first { $0.input == UIKeyCommand.inputEscape && $0.wantsPriorityOverSystemBehavior }
    }
    for _ in 0..<50 where escape() == nil { try await Task.sleep(for: .milliseconds(20)) }
    let command = try XCTUnwrap(escape())
    XCTAssertTrue(UIApplication.shared.sendAction(try XCTUnwrap(command.action), to: window, from: command, for: nil))
    XCTAssertFalse(store.showingActions)
    XCTAssertEqual(store.draft?.id, note.id)
    for _ in 0..<50 where escape() != nil { try await Task.sleep(for: .milliseconds(20)) }
    XCTAssertNil(escape())
  }

  @MainActor func testMapCommandsFollowTheActivePane() async throws {
    let scene = try XCTUnwrap(UIApplication.shared.connectedScenes.compactMap { $0 as? UIWindowScene }.first)
    let previous = scene.keyWindow
    let window = UIWindow(windowScene: scene)
    let controller = UIViewController()
    window.rootViewController = controller
    window.makeKeyAndVisible()
    defer { window.isHidden = true; previous?.makeKey() }
    let map = MapKeyView(frame: CGRect(x: 0, y: 0, width: 320, height: 400))
    controller.view.addSubview(map)
    var handled: [MapKey] = []
    map.action = { handled.append($0) }
    map.selectMap()
    XCTAssertFalse(map.canPerformAction(#selector(UIResponder.selectAll(_:)), withSender: nil))
    for key in MapKey.cardKeys {
      let command = try XCTUnwrap(controller.keyCommands?.first {
        $0.input == key.input && $0.modifierFlags == key.modifiers && $0.wantsPriorityOverSystemBehavior
      }, "Missing \(key) in \(controller.keyCommands?.compactMap(\.input) ?? [])")
      let selector = try XCTUnwrap(command.action)
      XCTAssertTrue(UIApplication.shared.sendAction(selector, to: window, from: command, for: nil))
    }
    await withCheckedContinuation { continuation in DispatchQueue.main.async { continuation.resume() } }
    XCTAssertEqual(handled, [.left, .right, .up, .down, .child, .sibling, .edit, .delete, .focusBranch])
    let field = UITextField(frame: CGRect(x: 0, y: 410, width: 200, height: 44))
    controller.view.addSubview(field)
    // The text-entry notification is scoped to its own window and pane.
    NotificationCenter.default.post(name: UITextField.textDidBeginEditingNotification, object: field)
    XCTAssertFalse(controller.keyCommands?.contains { $0.input == MapKey.child.input } ?? false)
    map.selectMap()
    map.removeFromSuperview()
    XCTAssertFalse(controller.keyCommands?.contains { $0.input == MapKey.child.input } ?? false)
  }

  @MainActor func testSelectionCommandsWaitForWindowAttachment() throws {
    let scene = try XCTUnwrap(UIApplication.shared.connectedScenes.compactMap { $0 as? UIWindowScene }.first)
    let previous = scene.keyWindow
    let window = UIWindow(windowScene: scene)
    defer { window.isHidden = true; previous?.makeKey() }
    let controller = UIViewController()
    window.rootViewController = controller
    window.makeKeyAndVisible()
    let map = MapKeyView(keys: MapKey.selectionKeys)
    map.action = { _ in }
    map.updateCommands()
    XCTAssertFalse(map.isFirstResponder)
    controller.view.addSubview(map)
    XCTAssertTrue(map.isFirstResponder)
    map.leaveMap()
    map.updateCommands()
    XCTAssertFalse(map.isFirstResponder)
    XCTAssertFalse(controller.keyCommands?.contains { $0.input == "a" && $0.modifierFlags == .command } ?? false)
  }

  @MainActor func testSelectionCommandsFollowTheActivePane() async throws {
    let scene = try XCTUnwrap(UIApplication.shared.connectedScenes.compactMap { $0 as? UIWindowScene }.first)
    let previous = scene.keyWindow
    let window = UIWindow(windowScene: scene)
    defer { window.isHidden = true; previous?.makeKey() }
    let topic = UUID()
    let cards = [NoteCard(topicId: topic, title: "A", highlightText: "First"),
                 NoteCard(topicId: topic, title: "B", notesText: "Second")]
    var copied: [String] = []
    var exits = 0
    let overlay = MapSelectionOverlay(cards: cards, bounds: [:], copyText: { copied.append($0) }, done: { exits += 1 })
    let controller = UIHostingController(rootView: overlay)
    window.rootViewController = controller
    window.makeKeyAndVisible()
    window.layoutIfNeeded()
    func command(_ input: String, _ modifiers: UIKeyModifierFlags) -> UIKeyCommand? {
      controller.keyCommands?.first {
        $0.input == input && $0.modifierFlags == modifiers && $0.wantsPriorityOverSystemBehavior
      }
    }
    func send(_ input: String, _ modifiers: UIKeyModifierFlags) async throws {
      let key = try XCTUnwrap(command(input, modifiers))
      let selector = try XCTUnwrap(key.action)
      XCTAssertTrue(UIApplication.shared.sendAction(selector, to: window, from: key, for: nil))
      await withCheckedContinuation { continuation in DispatchQueue.main.async { continuation.resume() } }
    }
    for _ in 0..<50 where command("a", .command) == nil { try await Task.sleep(for: .milliseconds(20)) }
    XCTAssertNil(command("a", []))
    XCTAssertNil(command("\t", []))
    try await send("c", .command)
    XCTAssertTrue(copied.isEmpty)
    XCTAssertEqual(exits, 0)
    try await send("a", .command)
    try await send("c", .command)
    XCTAssertEqual(copied, ["First\n\nSecond"])
    XCTAssertEqual(exits, 1)
    try await send(UIKeyCommand.inputEscape, [])
    XCTAssertEqual(exits, 2)
    XCTAssertEqual(copied.count, 1)

    // UIKit can send Edit menu selectors directly to the first responder.
    XCTAssertTrue(UIApplication.shared.sendAction(#selector(UIResponder.selectAll(_:)), to: nil, from: nil, for: nil))
    XCTAssertTrue(UIApplication.shared.sendAction(#selector(UIResponder.copy(_:)), to: nil, from: nil, for: nil))
    await withCheckedContinuation { continuation in DispatchQueue.main.async { continuation.resume() } }
    XCTAssertEqual(copied, ["First\n\nSecond", "First\n\nSecond"])
    XCTAssertEqual(exits, 3)

    // A queued command must not copy once a text field takes focus.
    let pending = try XCTUnwrap(command("c", .command))
    XCTAssertTrue(UIApplication.shared.sendAction(try XCTUnwrap(pending.action), to: window, from: pending, for: nil))
    let field = UITextField(frame: CGRect(x: 20, y: 80, width: 180, height: 44))
    controller.view.addSubview(field)
    XCTAssertTrue(field.becomeFirstResponder())
    XCTAssertNil(command("a", .command))
    XCTAssertNil(command("c", .command))
    XCTAssertNil(command(UIKeyCommand.inputEscape, []))
    await withCheckedContinuation { continuation in DispatchQueue.main.async { continuation.resume() } }
    XCTAssertEqual(copied.count, 2)
    XCTAssertEqual(exits, 3)
  }

  @MainActor func testLongInlineTitleAndHardwareReturn() async throws {
    let scene = try XCTUnwrap(UIApplication.shared.connectedScenes.compactMap { $0 as? UIWindowScene }.first)
    let previous = scene.keyWindow
    let window = UIWindow(windowScene: scene)
    defer { window.isHidden = true; previous?.makeKey() }
    let original = Array(repeating: "Wrapped", count: 22).joined(separator: "\n")
    var saved: String?
    let editor = InlineTitleEditorView(text: .constant(original), onCommit: { saved = $0 })
    window.rootViewController = UIHostingController(rootView: editor.frame(width: 180))
    window.makeKeyAndVisible()
    window.layoutIfNeeded()
    await withCheckedContinuation { continuation in DispatchQueue.main.async { continuation.resume() } }
    func findEditor(_ view: UIView) -> UITextView? {
      if let field = view as? UITextView { return field }
      return view.subviews.lazy.compactMap { findEditor($0) }.first
    }
    let field = try XCTUnwrap(findEditor(window))
    field.layoutIfNeeded()
    XCTAssertTrue(field.isScrollEnabled)
    XCTAssertGreaterThan(field.contentSize.height, field.bounds.height)
    field.selectedRange = NSRange(location: (field.text as NSString).length, length: 0)
    func pressReturn(_ modifiers: UIKeyModifierFlags) throws {
      let command = try XCTUnwrap(field.keyCommands?.first { $0.input == "\r" && $0.modifierFlags == modifiers })
      let selector = try XCTUnwrap(command.action)
      XCTAssertTrue(UIApplication.shared.sendAction(selector, to: field, from: command, for: nil))
    }
    try pressReturn(.shift)
    XCTAssertNil(saved)
    field.insertText("last character")
    try pressReturn([])
    XCTAssertEqual(saved, original + "\nlast character")
  }

  func testFreeformFoldControlClearsCloseNeighbors() throws {
    let topic = UUID()
    var parent = NoteCard(topicId: topic, title: "Root")
    parent.mindPos = CGPoint(x: 40, y: 40)
    var child = NoteCard(topicId: topic, title: "Child", groupNoteId: parent.id)
    let width = TreeLayoutConfiguration().nodeSize.width
    child.mindPos = CGPoint(x: 40 + width + 24, y: 40)
    let layout = MobileMapLayout([parent, child], freeform: true, foldable: [parent.id])
    let frame = try XCTUnwrap(layout.tree.frames[parent.id])
    XCTAssertEqual(layout.foldCenter(for: parent.id, frame: frame, hitSize: 44),
                   CGPoint(x: frame.maxX, y: frame.minY))
    child.mindPos = CGPoint(x: 40 + width + 80, y: 40)
    let roomy = MobileMapLayout([parent, child], freeform: true, foldable: [parent.id])
    XCTAssertEqual(roomy.foldCenter(for: parent.id, frame: frame, hitSize: 44),
                   MindMapBranchGeometry.foldCenter(frame))
  }

  private let library = Library(id: UUID())

  #if DEBUG
  @MainActor func testHostedCatalogOnlyPersistsInItsOwnPreferences() throws {
    let suite = "MarginGraph.Catalog." + UUID().uuidString
    let settings = try XCTUnwrap(UserDefaults(suiteName: suite))
    defer { settings.removePersistentDomain(forName: suite) }
    let storage = LibraryStorage.current
    let original = storage.defaults.stringArray(forKey: "libraries")
    let db = try Database(inMemory: true)
    let store = Store(defaults: settings)
    try store.activate(library, db)
    XCTAssertEqual(Store(defaults: settings).recentLibraries.map(\.id), [library.id])
    XCTAssertEqual(storage.defaults.stringArray(forKey: "libraries"), original)
    if storage.isolated {
      let fixture = Store()
      try fixture.activate(library, db)
      XCTAssertEqual(storage.defaults.stringArray(forKey: "libraries"), original)
      XCTAssertTrue(Store().recentLibraries.isEmpty)
    }
  }

  func testIsolatedLaunchReclaimsOnlyPreviousFixtureLibraries() throws {
    let manager = FileManager.default
    let suite = "MarginGraph.Test." + UUID().uuidString
    let normal = LibraryStorage()
    XCTAssertFalse(normal.isolated)
    XCTAssertEqual(normal.directory, .applicationSupportDirectory)
    XCTAssertEqual(normal.temporaryDirectory, .temporaryDirectory)
    XCTAssertTrue(normal.defaults === UserDefaults.standard)
    let original = library.root.appending(path: "keep.pdf")
    try Data("persistent".utf8).write(to: original)

    let first = LibraryStorage(testParent: library.root, suite: suite)
    defer { first.defaults.removePersistentDomain(forName: suite) }
    try first.preparation.get()
    XCTAssertTrue(first.isolated)
    XCTAssertEqual(first.temporaryDirectory, first.directory)
    let id = UUID().uuidString
    let alias = "libraryAlias." + id
    first.defaults.set("Archive", forKey: id)
    first.defaults.set("Travel", forKey: alias)
    XCTAssertNil(normal.defaults.string(forKey: id))
    XCTAssertNil(normal.defaults.string(forKey: alias))
    let files = ["Field recording.wav", "MarginGraph.sqlite", "Reading.bib"]
    for name in files {
      let subdirectory = first.directory.appending(path: UUID().uuidString)
      try manager.createDirectory(at: subdirectory, withIntermediateDirectories: true)
      try Data(name.utf8).write(to: subdirectory.appending(path: name))
    }
    // Another window in this process sees the same prepared files.
    try first.preparation.get()
    XCTAssertEqual(try manager.contentsOfDirectory(atPath: first.directory.path).count, files.count)
    let next = LibraryStorage(testParent: library.root, suite: suite)
    try next.preparation.get()
    XCTAssertEqual(next.directory, first.directory)
    XCTAssertTrue(try manager.contentsOfDirectory(atPath: next.directory.path).isEmpty)
    XCTAssertNil(next.defaults.string(forKey: id))
    XCTAssertNil(next.defaults.string(forKey: alias))
    XCTAssertEqual(try Data(contentsOf: original), Data("persistent".utf8))
  }
  #endif

  @MainActor func testStartupDefaultSurvivesLibraryChangesAndFallsBackWhenMissing() throws {
    let suite = UUID().uuidString
    let settings = try XCTUnwrap(UserDefaults(suiteName: suite))
    defer { settings.removePersistentDomain(forName: suite) }
    let other = Library(id: UUID())
    let original = Store(defaults: settings)
    try original.activate(library, Database(inMemory: true))
    try original.activate(other, Database(inMemory: true))
    XCTAssertEqual(original.startupLibrary.id, other.id)
    original.setDefaultLibrary(library.id)
    XCTAssertEqual(original.library.id, other.id)
    XCTAssertEqual(settings.string(forKey: "active"), other.id.uuidString)
    let reopened = Store(defaults: settings)
    XCTAssertEqual(reopened.startupLibrary.id, library.id)
    reopened.setDefaultLibrary(UUID())
    XCTAssertEqual(reopened.defaultLibrary?.id, library.id)
    settings.set([other.id.uuidString], forKey: "libraries")
    let missing = Store(defaults: settings)
    XCTAssertNil(missing.defaultLibrary)
    XCTAssertEqual(missing.startupLibrary.id, other.id)
    missing.setDefaultLibrary(nil)
    settings.set([library.id.uuidString, other.id.uuidString], forKey: "libraries")
    let lastOpened = Store(defaults: settings)
    XCTAssertEqual(lastOpened.startupLibrary.id, other.id)
  }

  @MainActor func testRecentLibrariesPersistDeduplicateAndIgnoreFailedOpens() throws {
    let suite = UUID().uuidString
    let settings = try XCTUnwrap(UserDefaults(suiteName: suite))
    defer { settings.removePersistentDomain(forName: suite) }
    let items = (0..<12).map { _ in Library(id: UUID()) }
    settings.set(items.map { $0.id.uuidString }, forKey: "libraries")
    settings.set(items[0].id.uuidString, forKey: "active")
    let store = Store(defaults: settings)
    XCTAssertEqual(store.recentLibraries.map(\.id), [items[0].id])
    let db = try Database(inMemory: true)
    for item in items { try store.activate(item, db) }
    store.setDefaultLibrary(items[1].id)
    try store.activate(items[5], db)
    let expected = [5, 11, 10, 9, 8, 7, 6, 4, 3, 2].map { items[$0].id }
    XCTAssertEqual(store.recentLibraries.map(\.id), expected)
    XCTAssertEqual(store.libraries.map(\.id), items.map(\.id))
    let broken = try Database(inMemory: true)
    try broken.execute("DROP TABLE topics")
    XCTAssertThrowsError(try store.activate(items[2], broken))
    XCTAssertTrue(store.db === db)
    XCTAssertEqual(store.library.id, items[5].id)
    XCTAssertEqual(store.recentLibraries.map(\.id), expected)
    let restarted = Store(defaults: settings)
    XCTAssertEqual(restarted.recentLibraries.map(\.id), expected)
    XCTAssertEqual(restarted.startupLibrary.id, items[1].id)
  }

  @MainActor func testRemovedLibraryIsRecoverableAndExcludedFromHistory() throws {
    let suite = UUID().uuidString
    let settings = try XCTUnwrap(UserDefaults(suiteName: suite))
    defer { settings.removePersistentDomain(forName: suite) }
    let other = Library(id: UUID())
    defer { other.alias = nil }
    other.alias = "Travel"
    let store = Store(defaults: settings)
    let db = try Database(inMemory: true)
    try store.activate(library, db)
    try store.activate(other, db)
    store.setDefaultLibrary(other.id)
    // The in-memory fallback has no file. A failed switch must leave
    // the active entry, its history and the startup choice intact.
    XCTAssertThrowsError(try store.removeFromList(other))
    XCTAssertEqual(store.library.id, other.id)
    XCTAssertEqual(store.defaultLibraryID, other.id)
    XCTAssertTrue(store.removedLibraries.isEmpty)
    try store.activate(library, db)
    try store.removeFromList(library)
    XCTAssertEqual(store.libraries.count, 2)
    try store.removeFromList(other)
    let restarted = Store(defaults: settings)
    XCTAssertEqual(restarted.libraries.map(\.id), [library.id])
    XCTAssertEqual(restarted.recentLibraries.map(\.id), [library.id])
    XCTAssertEqual(restarted.defaultLibraryID, library.id)
    let removed = try XCTUnwrap(restarted.removedLibraries.first)
    XCTAssertEqual(removed.name, "Travel")
    restarted.restoreToList(removed)
    restarted.restoreToList(removed)
    let restored = Store(defaults: settings)
    XCTAssertEqual(restored.libraries.map(\.id), [library.id, other.id])
    XCTAssertEqual(restored.recentLibraries.map(\.id), [library.id])
    XCTAssertTrue(restored.removedLibraries.isEmpty)
  }

  func testLibraryAliasPreservesOriginalNameIdentityAndDuplicateDisambiguation() {
    let other = Library(id: UUID())
    let original = library.originalName
    let database = library.database
    defer { library.alias = nil; other.alias = nil }
    library.alias = "  Research  "
    other.alias = "Research"
    XCTAssertEqual(Library(id: library.id).name, "Research")
    XCTAssertEqual(library.originalName, original)
    XCTAssertEqual(library.database, database)
    let items = [library, other]
    XCTAssertNotEqual(library.displayName(in: items), other.displayName(in: items))
    library.alias = "  "
    XCTAssertNil(library.alias)
    XCTAssertEqual(library.name, original)
    XCTAssertEqual(other.displayName(in: items), "Research")
  }

  override func setUpWithError() throws {
    try FileManager.default.createDirectory(at: library.root, withIntermediateDirectories: true)
  }
  override func tearDownWithError() throws {
    try FileManager.default.removeItem(at: library.root)
  }

  @MainActor func testSinglePageTabSavesItsPageWithoutAnotherScroll() async throws {
    let db = try Database(inMemory: true)
    let book = try await library.importSource(samplePDF(), db: db)
    let pages = Pages()
    pages.view.frame = CGRect(x: 0, y: 0, width: 390, height: 650)
    pages.show(book, library: library, cards: [], page: 1)
    XCTAssertEqual(try XCTUnwrap(pages.view.visibleReadingPosition()).index, 0)
    pages.setDisplayMode(.singlePage)
    pages.flushPosition { hash, index, offset in
      do { try db.updateDocumentPosition(md5: hash, pageIndex: index, pageOffsetY: offset) }
      catch { XCTFail(error.localizedDescription) }
    }
    let saved = try XCTUnwrap(db.getDocument(id: book.id))
    XCTAssertEqual(saved.lastPageIndex, 1)
    XCTAssertEqual(saved.lastPageOffsetY, 0)
    pages.show(saved, library: library, cards: [])
    XCTAssertEqual(pages.page, 1)
  }

  @MainActor func testDisplayModeReturnsToPassageUntilNavigation() async throws {
    let db = try Database(inMemory: true)
    let book = try await library.importSource(samplePDF(), db: db)
    let pages = Pages()
    let view = pages.view
    let host = ReaderPDFHost(view)
    host.frame = CGRect(x: 0, y: 0, width: 480, height: 340)
    host.layoutIfNeeded()
    pages.show(book, library: library, cards: [])
    let first = try XCTUnwrap(view.document?.page(at: 0))
    let point = CGPoint(x: 0, y: first.bounds(for: .cropBox).maxY - 125)
    view.go(to: PDFDestination(page: first, at: point))
    view.layoutIfNeeded()
    XCTAssertEqual(try XCTUnwrap(view.readingPositionAtTop()).offset, 125, accuracy: 2)
    for _ in 0..<2 {
      pages.setDisplayMode(.singlePage)
      pages.setDisplayMode(.continuous)
      let restored = try XCTUnwrap(view.readingPositionAtTop())
      XCTAssertEqual(restored.index, 0)
      XCTAssertEqual(restored.offset, 125, accuracy: 2)
    }
    pages.setDisplayMode(.singlePage)
    pages.go(1)
    pages.setDisplayMode(.continuous)
    XCTAssertEqual(pages.page, 1)
    XCTAssertTrue(view.currentPage === view.document?.page(at: 1))
    pages.go(0)
    view.go(to: PDFDestination(page: first, at: point))
    pages.setDisplayMode(.singlePage)
    pages.go(0)
    pages.setDisplayMode(.continuous)
    XCTAssertEqual(try XCTUnwrap(view.readingPositionAtTop()).offset, 0, accuracy: 2)
  }

  @MainActor func testDisplayModeKeepsPageAndSelection() async throws {
    let db = try Database(inMemory: true)
    let book = try await library.importSource(samplePDF(), db: db)
    let pages = Pages()
    pages.view.frame = CGRect(x: 0, y: 0, width: 390, height: 600)
    pages.show(book, library: library, cards: [], page: 1)
    let pdf = try XCTUnwrap(pages.view.document)
    let second = try XCTUnwrap(pdf.page(at: 1))
    let selection = try XCTUnwrap(second.selection(for: second.bounds(for: .cropBox)))
    pages.view.setCurrentSelection(selection, animate: false)
    for mode in [PDFReaderDisplayMode.singlePage, .continuous] {
      pages.setDisplayMode(mode)
      XCTAssertTrue(pages.view.displaysPageBreaks)
      XCTAssertEqual(pages.view.pageBreakMargins, UIEdgeInsets(top: 0.25, left: 0, bottom: 0.25, right: 0))
      XCTAssertFalse(pages.view.pageShadowsEnabled)
      for style in [UIUserInterfaceStyle.light, .dark] {
        let traits = UITraitCollection(userInterfaceStyle: style)
        XCTAssertEqual(pages.view.backgroundColor.resolvedColor(with: traits), UIColor(white: 1, alpha: 1))
      }
      if mode == .continuous {
        let first = try XCTUnwrap(pdf.page(at: 0))
        let bottom = pages.view.convert(first.bounds(for: .cropBox), from: first).maxY
        let top = pages.view.convert(second.bounds(for: .cropBox), from: second).minY
        XCTAssertEqual(top - bottom, 0.5 * pages.view.scaleFactor, accuracy: 1)
        let dividers = pages.view.horizontalPageDividerRects()
        XCTAssertFalse(dividers.isEmpty)
        for divider in dividers {
          XCTAssertEqual(divider.minX, pages.view.bounds.minX, accuracy: 0.1)
          XCTAssertEqual(divider.width, pages.view.bounds.width, accuracy: 0.1)
          XCTAssertEqual(divider.height, 0.5, accuracy: 0.01)
        }
      } else {
        XCTAssertTrue(pages.view.horizontalPageDividerRects().isEmpty)
      }
      XCTAssertEqual(pages.displayMode, mode)
      XCTAssertEqual(pages.page, 1)
      XCTAssertTrue(pages.view.document === pdf)
      XCTAssertEqual(pages.view.currentSelection?.string, selection.string)
    }
  }

  @MainActor func testDraftHandlesFollowSelectionWithoutEditingSavedPassage() throws {
    let pages = Pages()
    let view = pages.view
    let pdf = try XCTUnwrap(PDFDocument(url: samplePDF()))
    view.document = pdf
    let title = try XCTUnwrap(pdf.findString("Field notes", withOptions: []).first)
    let lines = PDFHighlightResolver.lineRects(from: title, document: pdf)
    let card = NoteCard(topicId: UUID(), highlightText: "Field notes", highlightRects: lines)
    let saved = try XCTUnwrap(HighlightPassage.passages(for: card, in: pdf).first)
    func host() -> ReaderPDFHost {
      let host = ReaderPDFHost(view)
      host.frame = CGRect(x: 0, y: 0, width: 420, height: 600)
      host.layoutIfNeeded()
      host.handles.save = { _ in XCTFail("Selecting text must leave the saved card alone") }
      host.selectionBar.configure(hasSelectedCard: true, covers: nil, perform: { _ in }, passage: saved)
      return host
    }
    let first = host()
    XCTAssertEqual(first.handles.target, .saved(saved))
    first.selectionBar.setDragSelection(title)
    XCTAssertEqual(first.handles.target, .draft(lines))
    pages.setDisplayMode(.singlePage)
    XCTAssertEqual(first.handles.target, .draft(lines))
    pages.setDisplayMode(.continuous)
    first.selectionBar.configure(hasSelectedCard: false, covers: nil, perform: nil)
    XCTAssertNil(first.handles.target)
    let second = host()
    XCTAssertEqual(second.handles.target, .draft(lines))
    let other = try XCTUnwrap(pdf.findString("Active recall", withOptions: []).first)
    view.setCurrentSelection(other, animate: false)
    XCTAssertNil(second.handles.target)
    view.clearSelection()
    XCTAssertEqual(second.handles.target, .saved(saved))
    let multi = try XCTUnwrap(title.copy() as? PDFSelection)
    multi.add(other)
    second.selectionBar.setDragSelection(multi)
    let both = PDFHighlightResolver.lineRects(from: multi, document: pdf)
    XCTAssertEqual(both.map(\.page), [0, 1])
    XCTAssertEqual(second.handles.target, .draft(both))
    XCTAssertTrue(view.hasTextSelection)
    view.clearSelection()
    XCTAssertFalse(view.hasTextSelection)
    XCTAssertTrue(view.draggedLines.isEmpty)
    XCTAssertEqual(second.handles.target, .saved(saved))
  }

  @MainActor func testDraftSelectionTintHidesWhileAdjustingHandle() throws {
    let pages = Pages()
    let view = pages.view
    let pdf = try XCTUnwrap(PDFDocument(url: samplePDF()))
    view.document = pdf
    let host = ReaderPDFHost(view)
    host.frame = CGRect(x: 0, y: 0, width: 420, height: 600)
    host.layoutIfNeeded()
    host.selectionBar.configure(hasSelectedCard: false, covers: nil, perform: { _ in })
    let title = try XCTUnwrap(pdf.findString("Field notes", withOptions: []).first)
    host.selectionBar.setDragSelection(title)
    XCTAssertTrue(host.selectionBar.hasTint)
    XCTAssertFalse(host.handles.hasPreview)
    host.selectionBar.setAdjustingSelection(true)
    XCTAssertFalse(host.selectionBar.hasTint)
    // Auto-scroll layout passes during a handle drag must not resurrect the old tint.
    host.selectionBar.setNeedsLayout()
    host.selectionBar.layoutIfNeeded()
    XCTAssertFalse(host.selectionBar.hasTint)
    host.selectionBar.setAdjustingSelection(false)
    host.selectionBar.layoutIfNeeded()
    XCTAssertTrue(host.selectionBar.hasTint)
  }

  @MainActor func testSavedHighlightPreviewMatchesCardColorAndHidesOnlyDraggedPassage() throws {
    let pages = Pages()
    let view = pages.view
    let pdf = try XCTUnwrap(PDFDocument(url: samplePDF()))
    view.document = pdf
    let host = ReaderPDFHost(view)
    host.frame = CGRect(x: 0, y: 0, width: 420, height: 600)
    host.layoutIfNeeded()

    let firstSel = try XCTUnwrap(pdf.findString("Field notes", withOptions: []).first)
    let secondSel = try XCTUnwrap(pdf.findString("Active recall", withOptions: []).first)
    let firstLines = PDFHighlightResolver.lineRects(from: firstSel, document: pdf)
    let secondLines = PDFHighlightResolver.lineRects(from: secondSel, document: pdf)
    let seg1 = ExcerptSegment(text: "Field notes", rects: firstLines)
    let seg2 = ExcerptSegment(text: "Active recall", rects: secondLines)
    var card = NoteCard(topicId: UUID(), highlightText: "Field notes", colorIndex: 3, highlightRects: firstLines)
    card.setPassages([seg1, seg2])

    let key = "MarginGraph-" + card.id.uuidString
    for rect in firstLines + secondLines {
      let ann = PDFAnnotation(bounds: rect.bounds, forType: .highlight, withProperties: nil)
      ann.contents = key
      ann.color = palette(card.colorIndex).withAlphaComponent(0.65)
      pdf.page(at: rect.page)?.addAnnotation(ann)
    }

    let firstPassage = try XCTUnwrap(HighlightPassage.passages(for: card, in: pdf).first)
    let page0 = try XCTUnwrap(pdf.page(at: 0))
    let page1 = try XCTUnwrap(pdf.page(at: 1))
    let initialPage0Count = page0.annotations.filter { $0.contents == key }.count
    let initialPage1Count = page1.annotations.filter { $0.contents == key }.count
    XCTAssertEqual(initialPage0Count, firstLines.count)
    XCTAssertEqual(initialPage1Count, secondLines.count)

    host.handles.update(.saved(firstPassage))
    host.handles.beginPreview(for: .saved(firstPassage), in: pdf)
    XCTAssertTrue(host.handles.hasPreview)
    XCTAssertEqual(host.handles.hiddenAnnotationCount, firstLines.count)
    XCTAssertEqual(page0.annotations.filter { $0.contents == key }.count, 0)
    // Sibling passage on page 1 must remain visible untouched.
    XCTAssertEqual(page1.annotations.filter { $0.contents == key }.count, secondLines.count)
    let expected = MarginNoteTheme.pdfHighlightOverlayUIColor(for: palette(card.colorIndex), alpha: 0.65).cgColor
    XCTAssertEqual(host.handles.previewFillColor, expected)
    XCTAssertNotEqual(host.handles.previewFillColor, UIColor(MarginNoteTheme.pdfDraftColor).cgColor)

    host.handles.endPreviewForTesting()
    XCTAssertFalse(host.handles.hasPreview)
    XCTAssertEqual(host.handles.hiddenAnnotationCount, 0)
    XCTAssertEqual(page0.annotations.filter { $0.contents == key }.count, initialPage0Count)
    XCTAssertEqual(page1.annotations.filter { $0.contents == key }.count, initialPage1Count)
  }

  @MainActor func testLiveScrollUpdatesPageImmediatelyAndKeepsScrollIndicatorFloating() async throws {
    let db = try Database(inMemory: true)
    let book = try await library.importSource(samplePDF(), db: db)
    let pages = Pages()
    let host = ReaderPDFHost(pages.view)
    host.frame = CGRect(x: 0, y: 0, width: 390, height: 500)
    host.layoutIfNeeded()
    pages.show(book, library: library, cards: [])
    pages.view.layoutDocumentView()
    pages.view.layoutIfNeeded()
    let scroll = try XCTUnwrap(pages.view.documentView?.enclosingScroll)
    XCTAssertEqual(scroll.contentInsetAdjustmentBehavior, .never)
    XCTAssertFalse(scroll.automaticallyAdjustsScrollIndicatorInsets)
    XCTAssertEqual(pages.page, 0)
    let maxOffset = scroll.contentSize.height - scroll.bounds.height
    XCTAssertGreaterThan(maxOffset, 100)
    scroll.contentOffset = CGPoint(x: 0, y: maxOffset)
    XCTAssertEqual(pages.page, 1)
    scroll.contentOffset = .zero
    XCTAssertEqual(pages.page, 0)
  }

  @MainActor func testTextToolStartsOnlyOnVisiblePDFWords() throws {
    let view = NotebookPDFView()
    let pdf = try XCTUnwrap(PDFDocument(url: samplePDF(numbered: true)))
    view.document = pdf
    let host = ReaderPDFHost(view)
    host.frame = CGRect(x: 0, y: 0, width: 420, height: 600)
    host.layoutIfNeeded()
    view.scaleFactor = 0.9
    view.layoutIfNeeded()
    let page = try XCTUnwrap(pdf.page(at: 0))
    func point(_ text: String) throws -> CGPoint {
      let match = try XCTUnwrap(pdf.findString(text, withOptions: []).first)
      let rect = view.convert(match.bounds(for: page), from: page)
      return CGPoint(x: rect.midX, y: rect.midY)
    }
    let title = try point("Field")
    let footer = try point("41")
    let existing = view.gestureRecognizers ?? []
    host.textTool = .text
    let exact = try XCTUnwrap(host.textAnchor(at: title))
    XCTAssertEqual(exact.1.x, view.convert(title, to: page).x, accuracy: 0.1)
    host.textTool = .list
    let word = try XCTUnwrap(host.textAnchor(at: title))
    let first = try XCTUnwrap(pdf.findString("Field", withOptions: []).first)
    XCTAssertEqual(word.1.x, first.bounds(for: page).minX, accuracy: 0.1)
    XCTAssertLessThan(word.1.x, exact.1.x)
    XCTAssertEqual(view.gestureRecognizers?.count, existing.count + 1)
    XCTAssertTrue(host.textAnchor(at: title)?.0 === page)
    XCTAssertNil(host.textAnchor(at: CGPoint(x: title.x, y: title.y + 38)))
    XCTAssertNotNil(host.textAnchor(at: footer))
    view.hidesPageNumbers = true
    XCTAssertNil(host.textAnchor(at: footer))
    XCTAssertTrue(host.textAnchor(at: title)?.0 === page)
    host.textTool = nil
    XCTAssertEqual(view.gestureRecognizers ?? [], existing)
  }

  @MainActor func testPrintedPageNumbersInSelectionsAndPackages() async throws {
    let db = try Database(inMemory: true)
    let book = try await library.importSource(samplePDF(numbered: true), db: db)
    let url = library.source(book)
    let original = try Data(contentsOf: url)
    let topic = try XCTUnwrap(db.allTopics().first)
    let pages = Pages()
    defer { UserDefaults.standard.removeObject(forKey: PDFPageNumberPreferences.key(for: book.md5)) }
    pages.show(book, library: library, cards: [])
    let pdf = try XCTUnwrap(pages.view.document)
    let page = try XCTUnwrap(pdf.page(at: 0))
    let selection = try XCTUnwrap(page.selection(for: page.bounds(for: .cropBox)))
    pages.setPageNumbersHidden(false)
    pages.view.setCurrentSelection(selection, animate: false)
    var card = try pages.excerpt(topic: topic.id)
    XCTAssertTrue(card.highlightText.contains("Page 41"))
    card.notesText = "Keep 41"
    try db.insertCard(card)
    pages.setPageNumbersHidden(true)
    pages.view.setCurrentSelection(selection, animate: false)
    let clean = try pages.excerpt(topic: topic.id)
    XCTAssertTrue(clean.highlightText.contains("Field notes"))
    XCTAssertFalse(clean.highlightText.contains("Page 41"))
    let footer = try XCTUnwrap(pdf.findString("Page 41", withOptions: []).first)
    pages.view.setCurrentSelection(footer, animate: false)
    XCTAssertThrowsError(try pages.excerpt(topic: topic.id))
    pages.view.clearSelection()
    pages.query = "Page 41"
    try await waitForPDFFind(pages)
    XCTAssertEqual(pages.matchCount, 0)
    pages.query = "Active recall"
    try await waitForPDFFind(pages)
    XCTAssertEqual(pages.page, 1)
    let box = footer.bounds(for: page).insetBy(dx: -3, dy: -3)
    let region = try XCTUnwrap(PDFCaptureRegion(page: page, from: box.origin, to: CGPoint(x: box.maxX, y: box.maxY)))
    let captured = try region.excerpt(in: pages.view, book: book, topic: topic.id, library: library)
    XCTAssertTrue(captured.highlightText.isEmpty)
    let imageURL = try XCTUnwrap(library.imageURL(XCTUnwrap(captured.highlightPicHash)))
    let image = try XCTUnwrap(UIImage(contentsOfFile: imageURL.path)?.cgImage)
    var gray = [UInt8](repeating: 0, count: image.width * image.height)
    gray.withUnsafeMutableBytes { bytes in
      let context = CGContext(data: bytes.baseAddress, width: image.width, height: image.height,
        bitsPerComponent: 8, bytesPerRow: image.width, space: CGColorSpaceCreateDeviceGray(), bitmapInfo: 0)!
      context.draw(image, in: CGRect(x: 0, y: 0, width: image.width, height: image.height))
    }
    XCTAssertGreaterThan(try XCTUnwrap(gray.min()), 245)
    let annotation = PDFAnnotation(bounds: footer.bounds(for: page), forType: .highlight, withProperties: nil)
    page.addAnnotation(annotation)
    XCTAssertTrue(try PDFImport.extract(pdf, topic: topic.id, hash: book.md5, cards: []).isEmpty)
    annotation.contents = "Keep this annotation"
    let imported = try PDFImport.extract(pdf, topic: topic.id, hash: book.md5, cards: [])
    XCTAssertEqual(imported.count, 1)
    XCTAssertEqual(imported.first?.notesText, annotation.contents)
    XCTAssertTrue(imported.first?.highlightRects.isEmpty == true)
    XCTAssertTrue(try PDFImport.extract(pdf, topic: topic.id, hash: book.md5, cards: imported).isEmpty)
    let reopened = Pages()
    reopened.show(book, library: library, cards: [])
    XCTAssertTrue(reopened.hidesPageNumbers)
    let archive = try library.exportPackage(.document(book.id), db: db)
    let copy = Library(id: UUID())
    defer {
      try? FileManager.default.removeItem(at: copy.root)
      try? FileManager.default.removeItem(at: archive.url.deletingLastPathComponent())
    }
    let (restored, missing) = try await copy.importMarginNote(archive.url)
    XCTAssertEqual(missing, 0)
    let exported = try XCTUnwrap(restored.allDocuments().first)
    let text = try XCTUnwrap(PDFDocument(url: copy.source(exported))?.string)
    XCTAssertTrue(text.contains("Field notes"))
    XCTAssertFalse(text.contains("Page 41"))
    XCTAssertFalse(text.contains("Page 42"))
    let saved = try XCTUnwrap(restored.getCard(id: card.id))
    XCTAssertFalse(saved.highlightText.contains("Page 41"))
    XCTAssertEqual(saved.notesText, "Keep 41")
    XCTAssertEqual(try Data(contentsOf: url), original)
    XCTAssertTrue(try XCTUnwrap(db.getCard(id: card.id)).highlightText.contains("Page 41"))
  }

  @MainActor func testPDFTextBoxPaletteRoundTrip() throws {
    let pdf = PDFDocument()
    let page = PDFPage()
    pdf.insert(page, at: 0)
    for (offset, color) in InkColor.allCases.enumerated() {
      let box = try PDFTextBox.make(id: UUID(), text: color.rawValue, color: color, size: 22,
                                    center: CGPoint(x: 120, y: 50 + 50 * offset), page: page.bounds(for: .cropBox))
      let mark = box.annotation()
      XCTAssertEqual(PDFTextBox.read(mark)?.color, color, String(describing: mark.fontColor))
      page.addAnnotation(mark)
    }
    let saved = try XCTUnwrap(PDFDocument(data: try XCTUnwrap(pdf.dataRepresentation())))
    let marks = try XCTUnwrap(saved.page(at: 0)).annotations
    XCTAssertEqual(marks.count, InkColor.allCases.count)
    for mark in marks {
      let box = try XCTUnwrap(PDFTextBox.read(mark))
      XCTAssertEqual(box.color.rawValue, box.text, String(describing: mark.fontColor))
    }
  }

  @MainActor func testPDFTextBoxVersionsAndEditing() async throws {
    let db = try Database(inMemory: true)
    let fixture = try XCTUnwrap(PDFDocument(url: samplePDF()))
    let second = try XCTUnwrap(fixture.page(at: 1))
    second.rotation = 90
    second.setBounds(CGRect(x: 15, y: 30, width: 370, height: 520), for: .cropBox)
    let foreign = PDFAnnotation(bounds: CGRect(x: 40, y: 60, width: 120, height: 28), forType: .freeText,
                                withProperties: nil)
    foreign.contents = "Other app"
    second.addAnnotation(foreign)
    XCTAssertNil(PDFTextBox.read(foreign))
    let url = library.root.appending(path: "Annotations.pdf")
    XCTAssertTrue(fixture.write(to: url))
    let book = try await library.importSource(url, db: db)
    let bytes = try Data(contentsOf: library.source(book))
    let pages = Pages()
    pages.view.frame = CGRect(x: 0, y: 0, width: 400, height: 800)
    pages.show(book, library: library, cards: [])
    let page = try XCTUnwrap(pages.view.document?.page(at: 1))
    let session = InkSession(pages: pages, tool: .textBox)
    let draft = PDFBoxDraft(page: 1, center: CGPoint(x: 383, y: 546), original: nil)
    XCTAssertThrowsError(try session.applyText(draft, text: "  ", color: .blue, size: 16))
    XCTAssertThrowsError(try session.applyText(draft, text: String(repeating: "long line\n", count: 80),
                                              color: .blue, size: 30))
    XCTAssertFalse(session.hasChanges)
    try session.applyText(draft, text: "Margin note", color: .blue, size: 22)
    let original = try XCTUnwrap(page.annotations.compactMap(PDFTextBox.read).first)
    XCTAssertEqual(original.color, .blue)
    XCTAssertEqual(original.size, 22)
    let bounds = page.bounds(for: .cropBox)
    XCTAssertTrue(bounds.contains(original.bounds))
    let moved = original.placed(at: CGPoint(x: 0, y: 0), in: bounds)
    XCTAssertEqual(moved.bounds.origin, bounds.origin)
    try session.setBox(on: 1, from: original, to: moved)
    try session.setBox(on: 1, from: moved, to: nil)
    XCTAssertFalse(session.hasChanges)
    XCTAssertTrue(session.edits.isEmpty)
    session.undo()
    XCTAssertTrue(session.hasChanges)
    session.undo()
    XCTAssertEqual(page.annotations.compactMap(PDFTextBox.read), [original])
    session.redo()
    let edit = PDFBoxDraft(page: 1, center: CGPoint(x: 150, y: 230), original: moved)
    let wording = "Read again\n复习"
    try session.applyText(edit, text: wording, color: .red, size: 16)
    session.draw([CGPoint(x: 10, y: 30), CGPoint(x: 80, y: 90)], on: 0)
    let changed = try InkEdit.save(session.edits, book: book, library: library, db: db)
    XCTAssertEqual(try Data(contentsOf: library.source(book)), bytes)
    XCTAssertThrowsError(try InkEdit.save(session.edits, book: book, library: library, db: db))
    let displayed = try XCTUnwrap(pages.view.document)
    let zoom = pages.view.scaleFactor
    XCTAssertFalse(session.adoptSavedVersion(changed, current: book))
    XCTAssertEqual(pages.book?.filePath, book.filePath)
    let current = try XCTUnwrap(db.getDocument(id: book.id))
    XCTAssertTrue(session.adoptSavedVersion(changed, current: current))
    XCTAssertEqual(pages.book?.filePath, changed.filePath)
    XCTAssertTrue(pages.view.document === displayed)
    XCTAssertTrue(pages.view.document?.page(at: 1) === page)
    XCTAssertEqual(pages.view.scaleFactor, zoom)
    XCTAssertEqual(page.annotations.compactMap(PDFTextBox.read).first?.text, wording)
    // Still verify a fresh open from the saved bytes independently.
    pages.show(changed, library: library, cards: [])
    let pdf = try XCTUnwrap(pages.view.document)
    XCTAssertFalse(pdf === displayed)
    let reopened = try XCTUnwrap(pdf.page(at: 1))
    XCTAssertTrue(reopened.annotations.contains { $0.contents == "Other app" })
    XCTAssertEqual(pdf.page(at: 0)?.annotations.compactMap(InkStroke.identifier).count, 1)
    let saved = try XCTUnwrap(reopened.annotations.compactMap(PDFTextBox.read).first)
    XCTAssertEqual(saved.id, original.id)
    XCTAssertEqual(saved.text, wording)
    XCTAssertEqual(saved.color, .red)
    XCTAssertEqual(saved.size, 16)
    XCTAssertEqual(saved.bounds.midX, 150, accuracy: 0.1)
    let cards = try PDFImport.extract(pdf, topic: UUID(), hash: changed.md5, cards: [])
    XCTAssertTrue(cards.contains { $0.notesText == wording && $0.startPage == 1 })
    let next = InkSession(pages: pages, tool: .textBox)
    try next.setBox(on: 1, from: saved, to: nil)
    next.undo()
    XCTAssertFalse(next.hasChanges)
    next.redo()
    XCTAssertTrue(next.hasChanges)
    next.discard()
    XCTAssertEqual(reopened.annotations.compactMap(PDFTextBox.read), [saved])
    try next.setBox(on: 1, from: saved, to: nil)
    let removed = try InkEdit.save(next.edits, book: changed, library: library, db: db)
    XCTAssertFalse(session.adoptSavedVersion(removed, current: removed))
    XCTAssertTrue(next.adoptSavedVersion(removed, current: removed))
    XCTAssertTrue(pages.view.document === pdf)
    let final = try XCTUnwrap(PDFDocument(url: library.source(removed)))
    XCTAssertEqual(final.page(at: 1)?.annotations.compactMap(\.contents), ["Other app"])
  }

  @MainActor func testInkVersionsAndTransfer() async throws {
    let db = try Database(inMemory: true)
    let input = try annotatedSample(samplePDF(), in: library.root)
    let source = try XCTUnwrap(PDFDocument(url: input))
    let rotated = try XCTUnwrap(source.page(at: 1))
    rotated.rotation = 90
    rotated.setBounds(CGRect(x: 15, y: 30, width: 370, height: 520), for: .cropBox)
    let foreign = PDFAnnotation(bounds: CGRect(x: 50,y: 50,width: 100,height: 100), forType: .ink, withProperties: nil)
    let path = UIBezierPath()
    path.move(to: .zero)
    path.addLine(to: CGPoint(x: 80,y: 80))
    foreign.add(path)
    rotated.addAnnotation(foreign)
    let fixture = library.root.appending(path: "Rotated.pdf")
    XCTAssertTrue(source.write(to: fixture))
    let book = try await library.importSource(fixture, db: db)
    let original = try Data(contentsOf: library.source(book))
    let stroke = InkStroke(points: [CGPoint(x: 80,y: 100),CGPoint(x: 180,y: 200)], width: 3, color: .blue, marker: false)
    let marker = InkStroke(points: [CGPoint(x: 40,y: 400),CGPoint(x: 210,y: 400)], width: 16, color: .yellow, marker: true)
    let changed = try InkEdit.save([.add(1,stroke),.add(0,marker)], book: book, library: library, db: db)
    XCTAssertEqual(try Data(contentsOf: library.source(book)), original)
    XCTAssertThrowsError(try InkEdit.save([.add(0,marker)], book: book, library: library, db: db))
    let pdf = try XCTUnwrap(PDFDocument(url: library.source(changed)))
    let page = try XCTUnwrap(pdf.page(at: 1))
    XCTAssertEqual(page.rotation, 90)
    XCTAssertEqual(page.bounds(for: .cropBox), rotated.bounds(for: .cropBox))
    let pen = try XCTUnwrap(page.annotations.first { InkStroke.identifier($0) == stroke.id })
    XCTAssertTrue(InkStroke.hit(pen, at: CGPoint(x: 130,y: 150), tolerance: 2))
    XCTAssertFalse(InkStroke.hit(pen, at: CGPoint(x: 90,y: 190), tolerance: 2))
    XCTAssertFalse(InkStroke.hit(foreign, at: CGPoint(x: 90,y: 90), tolerance: 2))
    XCTAssertEqual(pen.border?.lineWidth ?? 0, 3, accuracy: 0.1)
    let highlight = try XCTUnwrap(pdf.page(at: 0)?.annotations.first { InkStroke.identifier($0) == marker.id })
    // PDF stores color and opacity separately. Verify the actual page appearance.
    let sample = try XCTUnwrap(pdf.page(at: 0))
    let format = UIGraphicsImageRendererFormat()
    format.scale = 1
    let pixel = UIGraphicsImageRenderer(size: CGSize(width: 1,height: 1),format: format).image { context in
      UIColor.white.setFill()
      context.fill(CGRect(x:0,y:0,width:1,height:1))
      context.cgContext.translateBy(x:-100,y:401)
      context.cgContext.scaleBy(x:1,y:-1)
      sample.draw(with:.mediaBox,to:context.cgContext)
    }
    let rgb = try XCTUnwrap(CGContext(data:nil,width:1,height:1,bitsPerComponent:8,bytesPerRow:4,
      space:CGColorSpaceCreateDeviceRGB(),bitmapInfo:CGImageAlphaInfo.premultipliedLast.rawValue))
    rgb.draw(try XCTUnwrap(pixel.cgImage),in:CGRect(x:0,y:0,width:1,height:1))
    let bytes = try XCTUnwrap(rgb.data).assumingMemoryBound(to:UInt8.self)
    XCTAssertGreaterThan(bytes[0],230)
    XCTAssertGreaterThan(bytes[1],230)
    XCTAssertEqual(Double(bytes[2]),166,accuracy:20,"Marker opacity: "+String(describing:highlight.value(forAnnotationKey:PDFAnnotationKey(rawValue:"/CA"))))
    let erased = try InkEdit.save([.remove(1,stroke.id)], book: changed, library: library, db: db)
    let cleaned = try XCTUnwrap(PDFDocument(url: library.source(erased))?.page(at: 1))
    XCTAssertEqual(cleaned.annotations.filter { $0.type == "Ink" }.count, 1)
    XCTAssertTrue(cleaned.annotations.contains { $0.contents == "Second comment" })
    let (folder, _) = try library.exportFolder(db: db, into: library.root)
    let other = Library(id: UUID())
    defer { try? FileManager.default.removeItem(at: other.root) }
    let (copy, _) = try other.importFolder(folder)
    let imported = try XCTUnwrap(copy.getDocument(id: book.id))
    let prior = try XCTUnwrap(other.versions(imported, db: copy).previous)
    let restored = try PendingPDF(book: imported, library: other, action: .restore,
      url: other.root.appending(path: prior)).apply(db: copy)
    let restoredPDF = try XCTUnwrap(PDFDocument(url: other.source(restored)))
    XCTAssertTrue(try XCTUnwrap(restoredPDF.page(at: 1)).annotations.contains { InkStroke.identifier($0) == stroke.id })
  }

  @MainActor func testInkDraft() async throws {
    let db = try Database(inMemory: true)
    let book = try await library.importSource(samplePDF(), db: db)
    let session = InkSession(pages: Pages(), tool: .pen)
    session.pages.view.displayMode = .singlePage
    session.pages.show(book, library: library, cards: [])
    session.draw([CGPoint(x: 100,y: 100)], on: session.page)
    session.go(1)
    session.draw([CGPoint(x: 70,y: 70),CGPoint(x: 180,y: 180)], on: session.page)
    session.previewErase(at: CGPoint(x: 100,y: 100), on: session.page)
    session.finishErase(commit: true)
    XCTAssertEqual(session.history.count, 3)
    XCTAssertEqual(session.edits.count, 1)
    session.undo()
    session.undo()
    session.undo()
    XCTAssertEqual(session.page, 0)
    XCTAssertTrue(session.history.isEmpty)
    XCTAssertFalse(session.hasChanges)
    session.redo()
    XCTAssertTrue(session.hasChanges)
    session.draw([CGPoint(x: 50,y: 80),CGPoint(x: 70,y: 120)], on: session.page)
    XCTAssertTrue(session.future.isEmpty)
    XCTAssertNil(try library.versions(book, db: db).previous)
    XCTAssertTrue(try XCTUnwrap(PDFDocument(url: library.source(book))?.page(at: 0)).annotations.isEmpty)
  }

  @MainActor func testInlineInkDiscardRestoresOnlyItsOwnChanges() async throws {
    let db = try Database(inMemory: true)
    let book = try await library.importSource(samplePDF(), db: db)
    let pages = Pages()
    pages.view.frame = CGRect(x: 0, y: 0, width: 400, height: 900)
    pages.show(book, library: library, cards: [])
    let pdf = try XCTUnwrap(pages.view.document)
    let first = try XCTUnwrap(pdf.page(at: 0))
    let second = try XCTUnwrap(pdf.page(at: 1))
    let prior = InkStroke(points: [CGPoint(x: 60, y: 60), CGPoint(x: 160, y: 60)],
                          width: 3, color: .blue, marker: false)
    let note = PDFAnnotation(bounds: CGRect(x: 80, y: 50, width: 30, height: 16), forType: .highlight, withProperties: nil)
    first.addAnnotation(try prior.annotation())
    first.addAnnotation(note)
    let session = InkSession(pages: pages, tool: .marker)
    let start = pages.page
    session.draw([CGPoint(x: 70, y: 500), CGPoint(x: 160, y: 500)], on: 1)
    XCTAssertEqual(pages.page, start)
    XCTAssertEqual(second.annotations.compactMap(InkStroke.identifier).count, 1)
    session.select(.erase)
    session.previewErase(at: CGPoint(x: 100, y: 60), on: 0)
    session.finishErase(commit: true)
    XCTAssertTrue(first.annotations.compactMap(InkStroke.identifier).isEmpty)
    XCTAssertEqual(session.edits.count, 2)
    session.discard()
    XCTAssertTrue(pages.view.document === pdf)
    XCTAssertEqual(pages.page, start)
    XCTAssertEqual(first.annotations.compactMap(InkStroke.identifier), [prior.id])
    XCTAssertTrue(first.annotations.contains(note))
    XCTAssertTrue(second.annotations.isEmpty)
    XCTAssertTrue(session.history.isEmpty && session.future.isEmpty && !session.hasChanges)
    XCTAssertNil(try library.versions(book, db: db).previous)
  }

  @MainActor func testCancelledErasePreservesRedoAndOriginalInk() async throws {
    let db = try Database(inMemory: true)
    let book = try await library.importSource(samplePDF(), db: db)
    let pages = Pages()
    pages.view.frame = CGRect(x: 0, y: 0, width: 400, height: 800)
    pages.show(book, library: library, cards: [])
    let page = try XCTUnwrap(pages.view.document?.page(at: 0))
    let point = CGPoint(x: 80, y: 80)
    let stroke = InkStroke(points: [point, CGPoint(x: 130, y: 80)], width: 3, color: .red, marker: false)
    let mark = try stroke.annotation()
    page.addAnnotation(mark)
    let session = InkSession(pages: pages, tool: .pen)
    session.draw([CGPoint(x: 120, y: 300)], on: 0)
    session.undo()
    session.select(.erase)
    session.previewErase(at: point, on: 0)
    XCTAssertFalse(mark.shouldDisplay)
    XCTAssertTrue(session.history.isEmpty)
    session.finishErase(commit: false)
    XCTAssertTrue(mark.shouldDisplay)
    XCTAssertTrue(page.annotations.contains(mark))
    XCTAssertTrue(session.edits.isEmpty)
    XCTAssertEqual(session.future.count, 1)
    session.redo()
    XCTAssertEqual(page.annotations.compactMap(InkStroke.identifier).count, 2)
    session.previewErase(at: point, on: 0)
    session.finishErase(commit: true)
    session.undo()
    XCTAssertTrue(mark.shouldDisplay && page.annotations.contains(mark))
  }

  func testMaterializedNotebookReviewShelf() throws {
    let db = try Database(inMemory: true)
    let notebook = Topic(title: "Field notes")
    try db.insertTopic(notebook)
    let first = NoteCard(topicId: notebook.id, title: "One", highlightText: "A")
    let second = NoteCard(topicId: notebook.id, title: "Two", highlightText: "B")
    for card in [first, second] { try db.insertCard(card) }
    let deck = try db.createDeck(id: notebook.id, title: "Practice")
    let empty = try db.createDeck(title: "Empty")
    try db.addCardsToDeck(cardIds: [second.id], deckId: deck.id)
    let schedule = try StudySchedule.load(db)
    XCTAssertEqual(schedule.counts(for: .deck(deck.id)).total, 1)
    XCTAssertEqual(schedule.counts(for: .notebook(notebook.id)).total, 2)
    XCTAssertEqual(try StudySchedule.load(db, deck: deck.id).ids, [second.id])
    let shelf = ReviewDeckItem.shelf(decks: [empty, deck], notebooks: [notebook], lastReviewed: [:],
                                     deckCounts: { schedule.counts(for: .deck($0)) },
                                     notebookCounts: { schedule.counts(for: .notebook($0)) })
    XCTAssertEqual(shelf.map(\.title), ["Practice"])
    XCTAssertEqual(shelf.first?.dueCount, 1)
    XCTAssertEqual(shelf.first?.deckId, deck.id)
  }

  func testPracticeUsesLiveDeckMembershipAndKeepsScheduledReviewSeparate() throws {
    let db = try Database(inMemory: true)
    let topic = Topic(title: "Shared ID")
    try db.insertTopic(topic)
    let first = NoteCard(topicId: topic.id, title: "First", highlightText: "A")
    let second = NoteCard(topicId: topic.id, title: "Second", highlightText: "B")
    let outside = NoteCard(topicId: topic.id, title: "Outside", highlightText: "C")
    for card in [first, second, outside] { try db.insertCard(card) }
    let deck = try db.createDeck(id: topic.id, title: "Deck")
    try db.addCardsToDeck(cardIds: [first.id, second.id], deckId: deck.id)
    let item = ReviewDeckItem(id: deck.id, title: deck.title, dueCount: 0, totalCount: 2, deckId: deck.id)
    let now = Date(timeIntervalSince1970: 1_800_000_000)
    try db.insertReviewItem(ReviewItem(cardId: first.id, dueDate: now.addingTimeInterval(3600)))
    try db.insertReviewItem(ReviewItem(cardId: second.id, dueDate: now))
    let mixed = try StudySchedule.load(db, deck: item.deckId, now: now)
    XCTAssertEqual(try item.beginShelfReview(due: mixed.due(mixed.ids), all: mixed.ids, database: db), [second.id])
    try db.insertReviewItem(ReviewItem(cardId: second.id, dueDate: now.addingTimeInterval(7200)))
    let future = try StudySchedule.load(db, deck: item.deckId, now: now)
    XCTAssertEqual(future.due(future.ids), [])
    let cards = try item.beginShelfReview(due: future.due(future.ids), all: future.ids, database: db, now: now)
    XCTAssertEqual(Set(cards), [first.id, second.id])
    let before = try db.reviewItem(cardId: first.id)
    let grade = try ReviewChange.apply(.good, card: first.id, group: deck.id, db: db)
    try grade.undo(db)
    XCTAssertEqual(try db.reviewItem(cardId: first.id), before)
    XCTAssertEqual(try db.allDeckReviews()[deck.id], now)
    let library = try StudySchedule.load(db, now: now)
    XCTAssertEqual(library.due(library.ids), [outside.id])
  }

  func testLibraryScheduleAndUndo() throws {
    let db = try Database(inMemory: true)
    let a = Topic(title: "A"), b = Topic(title: "B")
    try db.insertTopic(a)
    try db.insertTopic(b)
    let root = NoteCard(topicId: a.id, title: "Synthetic root")
    var first = NoteCard(topicId: a.id, title: "First", highlightText: "Prompt")
    first.groupNoteId = root.id
    let second = NoteCard(topicId: b.id, title: "Second")
    for card in [root, first, second] { try db.insertCard(card) }
    let deck = try db.createDeck(title: "Mixed")
    let other = try db.createDeck(title: "Overlap")
    try db.addCardsToDeck(cardIds: [first.id, second.id], deckId: deck.id)
    try db.addCardsToDeck(cardIds: [first.id], deckId: other.id)
    let now = Date(timeIntervalSince1970: 1_800_000_000)
    let initialized = ReviewItem(cardId: first.id, dueDate: now)
    try db.insertReviewItem(initialized)
    try db.insertReviewItem(ReviewItem(cardId: second.id, intervalDays: 6, repetitions: 2,
      dueDate: now.addingTimeInterval(3600), lastReviewed: now.addingTimeInterval(-10)))
    let original = try db.reviewItem(cardId: second.id)
    let plan = try StudySchedule.load(db, now: now)
    XCTAssertEqual(Set(plan.ids), [first.id, second.id])
    XCTAssertEqual(plan.ids.count, 2)
    XCTAssertEqual(plan.previouslyReviewedDue, 0)
    XCTAssertEqual(try StudySchedule.load(db, now: now.addingTimeInterval(3600)).previouslyReviewedDue, 1)
    XCTAssertEqual(plan.due(plan.ids), [first.id])
    XCTAssertEqual(plan.upcoming.values.reduce(0,+), 1)
    XCTAssertEqual(try StudySchedule.load(db, topic: a.id).ids, [first.id])
    XCTAssertEqual(try StudySchedule.load(db, deck: other.id).ids, [first.id])
    XCTAssertEqual(try StudySchedule.load(db, now: now.addingTimeInterval(3600)).due(plan.ids).count, 2)
    let one = try ReviewChange.apply(.good, card: first.id, group: deck.id, db: db)
    let two = try ReviewChange.apply(.hard, card: second.id, group: deck.id, db: db)
    XCTAssertEqual(two.after.repetitions, 0)
    XCTAssertThrowsError(try one.undo(db))
    try two.undo(db)
    XCTAssertEqual(try db.reviewItem(cardId: second.id), original)
    XCTAssertEqual(try db.allDeckReviews()[deck.id], one.after.lastReviewed)
    try one.undo(db)
    XCTAssertEqual(try db.reviewItem(cardId: first.id), initialized)
    XCTAssertNil(try db.allDeckReviews()[deck.id])
    let fresh = NoteCard(topicId: b.id, title: "Never scheduled")
    try db.insertCard(fresh)
    let freshGrade = try ReviewChange.apply(.again, card: fresh.id, group: b.id, db: db)
    try freshGrade.undo(db)
    XCTAssertNil(try db.reviewItem(cardId: fresh.id))
    let changed = try ReviewChange.apply(.easy, card: first.id, group: deck.id, db: db)
    _ = try db.recordCardReview(id: first.id, quality: 4)
    XCTAssertThrowsError(try changed.undo(db))
    XCTAssertEqual(try db.reviewItem(cardId: first.id)?.intervalDays, 6)
  }

  @MainActor func testScannedCitationISBN() async throws {
    let bounds = CGRect(x: 0, y: 0, width: 900, height: 1100)
    let format = UIGraphicsImageRendererFormat()
    format.scale = 1
    let image = UIGraphicsImageRenderer(bounds: bounds, format: format).image { context in
      UIColor.white.setFill()
      context.fill(bounds)
      "ISBN 9780140328721".draw(
        at: CGPoint(x: 80, y: 200),
        withAttributes: [.font: UIFont.systemFont(ofSize: 56), .foregroundColor: UIColor.black])
    }
    let url = library.root.appending(path: "scan.pdf")
    try UIGraphicsPDFRenderer(bounds: bounds).writePDF(to: url) { context in
      context.beginPage()
      image.draw(in: bounds)
    }
    let page = try XCTUnwrap(PDFDocument(url: url)?.page(at: 0))
    XCTAssertFalse(page.string?.contains("9780140328721") == true)
    let details = await Task.detached { MobileCitation.inspect(url, title: "Scan") }.value
    XCTAssertEqual(details.fields["isbn"], "9780140328721")
    let known = try BibTeXLibrary.entry("@book{known, isbn={0-14-032872-6}}")
    XCTAssertEqual(ReferenceMetadata.match(details, in: [known]), known)
  }

  @MainActor func testNotebookISBNUsesSelectedFileAndOpenTabsWithoutChangingThem() async throws {
    let first = library.root.appendingPathComponent("Shelved.bib")
    let second = library.root.appendingPathComponent("Selected.bib")
    let source = Data("""
      @string{press = "Test Press"}
      @book{owned, title={Coast}, publisher=press, isbn={0-14-032872-6}, file={private.pdf}}
      """.utf8)
    try source.write(to: first)
    let other = try BibTeXLibrary.entry("@book{selected, title={Other}, isbn={9781932907001}}")
    try Data(other.source.utf8).write(to: second)
    let files = Bibliographies(defaults: nil)
    try await files.open(first)
    files.selectedKey = "owned"
    let selected = try await files.notebookCitation(isbn: "1-932907-00-9", selected: second, entries: [other])
    XCTAssertEqual(selected.draft.key, "selected")
    try await files.open(second)
    files.selectedKey = "selected"
    let active = files.active
    let picked = try BibliographyFile.open(first)
    for includeFirst in [false, true] {
      let editor = try await files.notebookCitation(isbn: "9780140328721",
        selected: includeFirst ? first : nil, entries: includeFirst ? picked.entries : [])
      var draft = editor.draft
      let copy = try draft.entry()
      XCTAssertEqual(copy.key, "owned")
      XCTAssertEqual(copy.fields["publisher"], "Test Press")
      XCTAssertNil(copy.fields["file"])
      XCTAssertNoThrow(try editor.validate(copy, in: []))
      draft.key = "selected"
      XCTAssertThrowsError(try editor.validate(draft.entry(), in: []))
      draft.key = "independent"
      XCTAssertNoThrow(try editor.validate(draft.entry(), in: []))
      XCTAssertEqual(files.active, active)
      XCTAssertEqual(files.selectedKey, "selected")
      XCTAssertNil(files.message)
    }
    XCTAssertEqual(try Data(contentsOf: first), source)
    XCTAssertEqual(try Data(contentsOf: second), Data(other.source.utf8))
  }

  @MainActor func testNotebookCitation() async throws {
    let db = try Database(inMemory: true)
    let book = try await library.importSource(samplePDF(), db: db)
    let topic = try XCTUnwrap(db.allTopics().first)
    let details = MobileCitation.inspect(library.source(book), title: book.title)
    XCTAssertNil(details.fields["file"])
    let generated = try details.entry(avoiding: [])
    XCTAssertEqual(try details.entry(avoiding: [generated.key]).key, generated.key + "_2")
    let catalog = try BibTeXLibrary(source: """
      @string{press = "Test Press"}
      @book{reading, title={Field notes}, publisher=press, file={private.pdf}}
      """)
    let match = try XCTUnwrap(ReferenceMetadata.match(details, in: catalog.entries))
    let copy = try MobileCitation.editable(match).entry()
    XCTAssertEqual(copy.fields["publisher"], "Test Press")
    XCTAssertNil(copy.fields["file"])
    let blank = MobileCitation.Editor()
    XCTAssertTrue(blank.draft.key.isEmpty)
    XCTAssertThrowsError(try blank.validate(copy, in: catalog.entries))
    let editor = MobileCitation.Editor(match, editing: true)
    XCTAssertNoThrow(try editor.validate(copy, in: catalog.entries))
    XCTAssertThrowsError(try editor.validate(match, in: catalog.entries))
    var draft = editor.draft
    XCTAssertEqual(draft.fieldSuggestions(matching: "place of publication").map(\.name), ["location"])
    draft.fields.append(.init(name: "Location", value: "Shanghai"))
    XCTAssertTrue(draft.fieldSuggestions(matching: "place of publication").isEmpty)
    draft.fields[draft.fields.count - 1].name = "readinggroup"
    XCTAssertEqual(try draft.entry().fields["readinggroup"], "Shanghai")
    XCTAssertNil(try db.citation(topic: topic.id))
    try db.saveCitation(copy, topic: topic.id)
    let saved = try db.citation(topic: topic.id)
    XCTAssertEqual(saved, copy)
    XCTAssertEqual(try db.notebookCitations(), [topic.id: copy])
    let (folder, _) = try library.exportFolder(db: db, into: library.root)
    let other = Library(id: UUID())
    defer { try? FileManager.default.removeItem(at: other.root) }
    let (transferred, _) = try other.importFolder(folder)
    XCTAssertEqual(try transferred.citation(topic: topic.id), copy)
    XCTAssertTrue(OrgExporter.export(topic: topic, cards: [], reference: saved).contains("cite:&reading"))
    try db.saveCitation(nil, topic: topic.id)
    XCTAssertTrue(try db.notebookCitations().isEmpty)
    XCTAssertNil(try db.citation(topic: topic.id))
    try db.saveCitation(generated, topic: topic.id)
    try db.deleteTopic(id: topic.id)
    XCTAssertNil(try db.citation(topic: topic.id))
  }

  @MainActor func testPDFRoundTripAndReview() async throws {
    let db = try Database(inMemory: true)
    let input = try samplePDF()
    let book = try await library.importSource(input, db: db)
    let duplicate = try await library.importSource(input, db: db)
    XCTAssertEqual(book.id, duplicate.id)
    XCTAssertEqual(try db.allTopics().count, 1)
    let topic = try XCTUnwrap(db.allTopics().first)
    try db.setBookmark(md5: book.md5, pageIndex: 1, isBookmarked: true)
    XCTAssertEqual(try db.getBookmarks(for: book.md5), [1])
    XCTAssertTrue(try db.getBookmarks(for: "another").isEmpty)
    try db.setBookmark(md5: book.md5, pageIndex: 1, isBookmarked: false)
    XCTAssertTrue(try db.getBookmarks(for: book.md5).isEmpty)
    let pages = Pages()
    pages.show(book, library: library, cards: [])
    pages.query = "Active recall"
    try await waitForPDFFind(pages)
    let card = try pages.excerpt(topic: topic.id)
    XCTAssertEqual(card.startPage, 1)
    XCTAssertFalse(card.highlightRects.isEmpty)
    try db.insertCard(card)
    pages.mark([card])
    let pdf = try XCTUnwrap(pages.view.document)
    let page = try XCTUnwrap(pdf.page(at: 1))
    XCTAssertTrue(page.annotations.contains { $0.type == "Highlight" })
    XCTAssertTrue(try PDFImport.extract(pdf, topic: topic.id, hash: book.md5, cards: []).isEmpty)
    let annotated = library.root.appending(path: "annotated.pdf")
    XCTAssertTrue(pdf.write(to: annotated))
    XCTAssertFalse(try XCTUnwrap(PDFDocument(url: annotated)?.page(at: 1)).annotations.isEmpty)
    XCTAssertTrue(
      try XCTUnwrap(PDFDocument(url: library.source(book))?.page(at: 1)).annotations.isEmpty)
    let external = PDFAnnotation(
      bounds: card.highlightRects.first.map {
        CGRect(x: $0.x, y: $0.y, width: $0.width, height: $0.height)
      } ?? .zero, forType: .underline, withProperties: nil)
    page.addAnnotation(external)
    let imported = try PDFImport.extract(pdf, topic: topic.id, hash: book.md5, cards: [])
    XCTAssertEqual(imported.count, 1)
    XCTAssertTrue(
      try PDFImport.extract(pdf, topic: topic.id, hash: book.md5, cards: imported).isEmpty)
    let deck = try db.createDeck(title: "Review")
    try db.addCardsToDeck(cardIds: [card.id], deckId: deck.id)
    XCTAssertEqual(try db.dueCardsForDeck(deckId: deck.id).count, 1)
    try db.recordCardReview(id: card.id, quality: 4)
    XCTAssertTrue(try db.dueCardsForDeck(deckId: deck.id).isEmpty)
    for export in [
      MarkdownExporter.export(topic: topic, cards: [card]),
      OPMLExporter.export(topic: topic, cards: [card]),
      OrgExporter.export(topic: topic, cards: [card]),
    ] {
      XCTAssertTrue(export.contains("Active recall"), export)
    }
  }

  @MainActor func testReconnectPreservesDesktopIdentity() async throws {
    let db = try Database(inMemory: true)
    let book = Document(
      title: "Desktop", filePath: "/Volumes/Books/Original.pdf", md5: "legacy-hash", totalPages: 2)
    try db.insertDocument(book)
    let topic = Topic(title: "Study", bookMD5List: [book.md5])
    try db.insertTopic(topic)
    let attached = try await library.importSource(
      samplePDF(), db: db, replacing: book, topic: topic.id)
    XCTAssertEqual(attached.id, book.id)
    XCTAssertEqual(try db.getDocument(id: book.id)?.filePath, book.filePath)
    XCTAssertEqual(try db.documentsForTopic(id: topic.id).map(\.md5), [book.md5])
    XCTAssertEqual(PDFDocument(url: library.source(book))?.pageCount, 2)
  }

  @MainActor func testVideoExcerptPosterAndPlaybackBoundary() async throws {
    let db = try Database(inMemory: true)
    let file = try XCTUnwrap(Bundle(for: Self.self).url(forResource: "Color bars", withExtension: "mp4"))
    let book = try await library.importSource(file, db: db)
    let topic = try XCTUnwrap(db.allTopics().first)
    let url = library.source(book)
    let duration = try await AVURLAsset(url: url).load(.duration).seconds
    let frames = await MediaTimeline.thumbnails(url: url, duration: duration)
    let firstFrame = try XCTUnwrap(frames.first), lastFrame = try XCTUnwrap(frames.last)
    XCTAssertLessThan(firstFrame.time, 0.1)
    // The two-second fixture has four frames at half-second intervals.
    XCTAssertEqual(lastFrame.time, 1.5, accuracy: 0.01)
    XCTAssertNotEqual(firstFrame.image.pngData(), lastFrame.image.pngData())
    let range = try XCTUnwrap(MediaExcerpt.nextThirtySeconds(at: 0.5, duration: duration))
    XCTAssertEqual(range.end, 2, accuracy: 0.01)
    let hash = try MediaStorage(library: library).generateVideoPosterFrame(url: url, timestampSeconds: range.start)
    let card = range.card(for: book, topic: topic.id, after: [], poster: hash)
    _ = try MapNoteCreation(card: card, layer: nil).insert(in: db, attachedTo: book)
    XCTAssertEqual(try db.getCard(id: card.id)?.highlightPicHash, hash)
    XCTAssertNotNil(UIImage(contentsOfFile: try XCTUnwrap(library.imageURL(hash)).path))
    let pages = Pages()
    pages.show(book, library: library, cards: [card])
    let player = try XCTUnwrap(pages.player)
    let item = try XCTUnwrap(player.currentItem)
    let ended = XCTNSNotificationExpectation(name: .AVPlayerItemDidPlayToEndTime, object: item)
    pages.playPassage(from: 0.5, to: 1.5)
    // A requested rate of 1 before the item is ready is not evidence that
    // playback actually started. Require the playhead to leave the seek point.
    let advanced = XCTNSPredicateExpectation(predicate: NSPredicate { _, _ in
      player.currentTime().seconds > 0.5
    }, object: player)
    let result = await XCTWaiter.fulfillment(of: [advanced, ended], timeout: 10)
    XCTAssertEqual(result, .completed, """
      item=\(item.status.rawValue) control=\(player.timeControlStatus.rawValue) rate=\(player.rate)
      waiting=\(player.reasonForWaitingToPlay?.rawValue ?? "-") error=\(String(describing: item.error))
      position=\(player.currentTime().seconds) stop=\(item.forwardPlaybackEndTime.seconds)
      """)
    XCTAssertEqual(player.currentTime().seconds, 1.5, accuracy: 0.1)
    XCTAssertEqual(player.rate, 0)
    pages.show(nil, library: library, cards: [])
    XCTAssertNil(pages.player)
  }

  func testShelfVideoPosterIsBoundedAndInvalidSourcesCanRecover() async throws {
    let file = try XCTUnwrap(Bundle(for: Self.self).url(forResource: "Color bars", withExtension: "mp4"))
    let url = library.root.appending(path: "Clip.mp4")
    let covers = Covers()
    let missing = await covers.image(url, video: true)
    XCTAssertNil(missing)
    try FileManager.default.copyItem(at: file, to: url)
    let poster = await covers.image(url, video: true)
    let image = try XCTUnwrap(poster?.cgImage)
    XCTAssertGreaterThan(image.width, image.height)
    XCTAssertLessThanOrEqual(image.width, 340)
    XCTAssertLessThanOrEqual(image.height, 420)
    let again = await covers.image(url, video: true)
    XCTAssertTrue(again === poster)
  }

  @MainActor func testVideoPassageStartsOnlyAfterPositioningAndUsesLatestCard() async throws {
    let db = try Database(inMemory: true)
    let file = try XCTUnwrap(Bundle(for: Self.self).url(forResource: "Color bars", withExtension: "mp4"))
    let book = try await library.importSource(file, db: db)
    let pages = Pages()
    pages.show(book, library: library, cards: [])
    let player = try XCTUnwrap(pages.player)
    let item = try XCTUnwrap(player.currentItem)
    let ended = XCTNSNotificationExpectation(name: .AVPlayerItemDidPlayToEndTime, object: item)
    pages.playPassage(from: 0.1, to: 0.4)
    XCTAssertEqual(player.rate, 0, "Do not start before the first seek finishes")
    pages.playPassage(from: 0.75, to: 1.75)
    XCTAssertEqual(player.rate, 0, "The second request must replace the first before starting")
    let result = await XCTWaiter.fulfillment(of: [ended], timeout: 10)
    XCTAssertEqual(result, .completed, """
      item=\(item.status.rawValue) rate=\(player.rate) status=\(player.timeControlStatus.rawValue)
      position=\(player.currentTime().seconds) pending=\(pages.passageStart != nil)
      stop=\(item.forwardPlaybackEndTime.seconds) error=\(String(describing: item.error))
      """)
    XCTAssertEqual(player.currentTime().seconds, 1.75, accuracy: 0.1)
    XCTAssertEqual(player.rate, 0)
  }

  @MainActor func testPendingPassageCannotResumeAfterPauseOrDocumentChange() async throws {
    let db = try Database(inMemory: true)
    let file = try XCTUnwrap(Bundle(for: Self.self).url(forResource: "Color bars", withExtension: "mp4"))
    let book = try await library.importSource(file, db: db)
    let pages = Pages()
    pages.show(book, library: library, cards: [])
    let player = try XCTUnwrap(pages.player)
    let item = try XCTUnwrap(player.currentItem)
    pages.playPassage(from: 0.5, to: 1.5)
    let paused = try XCTUnwrap(pages.passageStart)
    pages.pauseMedia()
    await paused.value
    XCTAssertEqual(player.rate, 0)
    XCTAssertFalse(item.forwardPlaybackEndTime.isValid)
    XCTAssertNil(pages.passageStart)

    pages.playPassage(from: 0.25, to: 1.25)
    let replaced = try XCTUnwrap(pages.passageStart)
    pages.show(book, library: library, cards: [])
    await replaced.value
    XCTAssertFalse(pages.player === player)
    XCTAssertEqual(player.rate, 0)
    XCTAssertEqual(pages.player?.rate, 0)
    XCTAssertFalse(item.forwardPlaybackEndTime.isValid)
    XCTAssertNil(pages.passageStart)
  }

  func testAudioAndTimestamp() async throws {
    let db = try Database(inMemory: true)
    let input = library.root.appending(path: "recording.wav")
    let format = try XCTUnwrap(AVAudioFormat(standardFormatWithSampleRate: 8000, channels: 1))
    do {
      let file = try AVAudioFile(forWriting: input, settings: format.settings)
      let buffer = try XCTUnwrap(AVAudioPCMBuffer(pcmFormat: format, frameCapacity: 8000))
      buffer.frameLength = 8000
      try file.write(from: buffer)
    }
    let book = try await library.importSource(input, db: db)
    XCTAssertEqual(book.documentType, "audio")
    let playable = try await AVURLAsset(url: library.source(book)).load(.isPlayable)
    XCTAssertTrue(playable)
    let topic = try XCTUnwrap(db.allTopics().first)
    let card = NoteCard(
      topicId: topic.id, bookMD5: book.md5, title: "Listen", mediaType: "audio", videoStartTime: 0.5
    )
    try db.insertCard(card)
    XCTAssertEqual(try db.getCard(id: card.id)?.videoStartTime, 0.5)
    let backwards = try XCTUnwrap(MediaExcerpt.marked(from: 33, to: 12, duration: 36))
    XCTAssertEqual(backwards.start, 12)
    XCTAssertEqual(backwards.end, 33)
    XCTAssertEqual(MediaExcerpt.marked(from: 1, to: 1, duration: 36)?.end, 3)
    XCTAssertEqual(MediaExcerpt.marked(from: 35, to: 35.1, duration: 36)?.end, 36)
    XCTAssertNil(MediaExcerpt.marked(from: 36, to: 36, duration: 36))
    XCTAssertNil(MediaExcerpt.marked(from: .nan, to: 1, duration: 36))
    let nearEnd = try XCTUnwrap(MediaExcerpt.nextThirtySeconds(at: 0.75, duration: 1))
    let excerpt = nearEnd.card(for: book, topic: topic.id, after: [card], poster: nil)
    _ = try MapNoteCreation(card: excerpt, layer: nil).insert(in: db, attachedTo: book)
    let saved = try XCTUnwrap(db.getCard(id: excerpt.id))
    XCTAssertEqual(saved.bookMD5, book.md5)
    XCTAssertEqual(saved.mediaType, "audio")
    XCTAssertEqual(saved.videoStartTime, 0.75)
    XCTAssertEqual(saved.videoEndTime, 1)
    XCTAssertEqual(saved.colorIndex, 1)
    XCTAssertEqual(MediaExcerpt.nextThirtySeconds(at: 9, duration: 60)?.end, 39)
    XCTAssertNil(MediaExcerpt.nextThirtySeconds(at: 1, duration: 1))
    XCTAssertNil(MediaExcerpt.nextThirtySeconds(at: .nan, duration: 10))
    XCTAssertNil(MediaExcerpt.nextThirtySeconds(at: 0, duration: .infinity))
  }
}

extension StudyTests {
  @MainActor func testNativeImageQuoteNavigationResizeAndUndo() async throws {
    let input = try sampleMarginNote(in: library.root, extraPath: "Unknown/attachment.bin")
    let source = Library(stagingIn: library.root)
    let (db, _) = try await source.importMarginNote(input)
    let book = try XCTUnwrap(db.allDocuments().first)
    let topic = try XCTUnwrap(db.allTopics().first)
    let card = try XCTUnwrap(db.cardsForTopic(id: topic.id).first { $0.title == "Archive card" })
    let image = try XCTUnwrap(source.imageURL(XCTUnwrap(card.highlightPicHash)))
    let bytes = try Data(contentsOf: image)
    let pages = Pages()
    pages.view.frame = CGRect(x: 0, y: 0, width: 390, height: 640)
    pages.show(book, library: source, cards: [card], page: 0)
    let pdf = try XCTUnwrap(pages.view.document)
    let page = try XCTUnwrap(pdf.page(at: 1))
    XCTAssertTrue(card.lines(in: pdf).isEmpty)
    let lines = try XCTUnwrap(pages.resolvedTextLines[card.id])
    let line = try XCTUnwrap(lines.first)
    XCTAssertEqual(page.selection(for: line.bounds)?.string, "Active recall")
    XCTAssertEqual(page.annotations.count, 1)
    pages.reveal(card)
    pages.view.layoutIfNeeded()
    XCTAssertEqual(pages.page, 1)
    let point = pages.view.convert(CGPoint(x: line.bounds.midX, y: line.bounds.midY), from: page)
    XCTAssertEqual(pages.hits(at: point), [card.id])
    XCTAssertEqual(try exportedBytes(.document(book.id), library: source, db: db), try Data(contentsOf: input))
    let passage = try XCTUnwrap(HighlightPassage.passages(for: card, in: pdf, resolvedTextLines: lines).first)
    let word = try XCTUnwrap(pdf.findString("Active", withOptions: []).first)
    let edit = try XCTUnwrap(passage.edit(selection: word, in: pdf))
    try edit.apply(in: db, forward: true)
    let changed = try XCTUnwrap(db.getCard(id: card.id))
    XCTAssertEqual(changed.highlightText, "Active")
    XCTAssertEqual(changed.highlightPicHash, card.highlightPicHash)
    pages.mark([changed])
    XCTAssertEqual(pages.resolvedTextLines[card.id], changed.highlightRects)
    try edit.apply(in: db, forward: false)
    var restored = try XCTUnwrap(db.getCard(id: card.id))
    XCTAssertTrue(restored.highlightRects.isEmpty)
    XCTAssertNil(restored.startPos)
    XCTAssertNil(restored.endPage)
    pages.mark([restored])
    XCTAssertEqual(pages.resolvedTextLines[card.id], lines)
    XCTAssertEqual(try Data(contentsOf: image), bytes)

    restored.notesText = "Keep this change"
    try db.updateCard(restored)
    let package = try source.exportPackage(.document(book.id), db: db)
    defer { try? FileManager.default.removeItem(at: package.url.deletingLastPathComponent()) }
    let copy = Library(stagingIn: library.root)
    let (reopened, _) = try await copy.importMarginNote(package.url)
    let imported = try XCTUnwrap(reopened.getCard(id: card.id))
    XCTAssertEqual(imported.notesText, restored.notesText)
    XCTAssertEqual(imported.endPage, 1)
    pages.show(try XCTUnwrap(reopened.allDocuments().first), library: copy, cards: [imported])
    XCTAssertEqual(pages.resolvedTextLines[card.id], lines)
  }

  @MainActor func testImageQuoteRejectsAmbiguousOrUnrelatedText() async throws {
    let db = try Database(inMemory: true)
    let file = library.root.appending(path: "Captions.pdf")
    try UIGraphicsPDFRenderer(bounds: CGRect(x: 0, y: 0, width: 400, height: 600)).writePDF(to: file) { ctx in
      ctx.beginPage()
      for (index, text) in ["Same caption", "Different", "Same caption"].enumerated() {
        text.draw(at: CGPoint(x: 25, y: 55 + index * 50), withAttributes: [.font: UIFont.systemFont(ofSize: 18)])
      }
    }
    let book = try await library.importSource(file, db: db)
    let topic = try XCTUnwrap(db.allTopics().first)
    let pages = Pages()
    pages.view.frame = CGRect(x: 0, y: 0, width: 390, height: 640)
    let card = NoteCard(topicId: topic.id, bookMD5: book.md5, highlightText: "Same caption",
                        startPage: 0, highlightPicHash: try library.saveImage(sampleChart()))
    pages.show(book, library: library, cards: [card])
    let pdf = try XCTUnwrap(pages.view.document)
    let page = try XCTUnwrap(pdf.page(at: 0))
    let box = try XCTUnwrap(pdf.findString("Same caption", withOptions: []).last).bounds(for: page)
    let tap = pages.view.convert(CGPoint(x: box.midX, y: box.midY), from: page)
    XCTAssertTrue(page.annotations.isEmpty)
    var endpoint = card
    endpoint.startPos = CGPoint(x: box.minX + 1, y: box.midY)
    endpoint.endPos = CGPoint(x: box.maxX - 1, y: box.midY)
    pages.mark([endpoint])
    XCTAssertEqual(pages.resolvedTextLines[card.id]?.first?.bounds, box)
    XCTAssertEqual(pages.hits(at: tap), [card.id])
    endpoint.highlightText = "Different"
    pages.mark([endpoint])
    XCTAssertTrue(pages.hits(at: tap).isEmpty)
    let whole = try XCTUnwrap(page.selection(for: page.bounds(for: .cropBox)))
    let fullText = PDFHighlightResolver.normalizeExcerptParagraphs(whole)
    for text in ["Different", "different", "Corrected OCR", fullText, ""] {
      var candidate = card
      candidate.highlightText = text
      pages.mark([candidate])
      XCTAssertEqual(page.annotations.count, text == "Different" ? 1 : 0, text)
      XCTAssertEqual(pages.resolvedTextLines[card.id] != nil, text == "Different", text)
    }
    let exclusions: [(inout NoteCard) -> Void] = [
      { $0.startPos = .zero }, { $0.endPage = 1 }, { $0.videoStartTime = 1 },
      { $0.bookMD5 = "other" }, { $0.excerptSegments = [ExcerptSegment(text: "Different")] },
    ]
    for exclude in exclusions {
      var excluded = card
      excluded.highlightText = "Different"
      exclude(&excluded)
      pages.mark([excluded])
      XCTAssertTrue(page.annotations.isEmpty)
    }
  }

  @MainActor func testCapturedTextHandlesPreserveImageAndRestoreCrop() async throws {
    let db = try Database(inMemory: true)
    let book = try await library.importSource(samplePDF(), db: db)
    let topic = try XCTUnwrap(db.allTopics().first)
    let pages = Pages()
    pages.view.frame = CGRect(x: 0, y: 0, width: 500, height: 700)
    pages.show(book, library: library, cards: [])
    let pdf = try XCTUnwrap(pages.view.document)
    let page = try XCTUnwrap(pdf.page(at: 0))
    let region = try XCTUnwrap(PDFCaptureRegion(page: page, from: .zero, to: CGPoint(x: 400, y: 600)))
    let card = try region.excerpt(in: pages.view, book: book, topic: topic.id, library: library)
    let url = try XCTUnwrap(library.imageURL(XCTUnwrap(card.highlightPicHash)))
    let bytes = try Data(contentsOf: url)
    try db.insertCard(card)
    func passage(_ item: NoteCard) -> HighlightPassage? {
      pages.mark([item])
      return HighlightPassage.passages(for: item, in: pdf, resolvedTextLines: pages.resolvedTextLines[item.id]).first
    }
    let original = try XCTUnwrap(passage(card))
    XCTAssertGreaterThan(original.lines.count, 1)
    XCTAssertEqual(original.lines.first?.bounds, pdf.findString("Field notes", withOptions: []).first?.bounds(for: page))
    XCTAssertEqual(try db.getCard(id: card.id)?.highlightRects, card.highlightRects)
    let word = try XCTUnwrap(pdf.findString("Field", withOptions: []).first)
    let edit = try XCTUnwrap(original.edit(selection: word, in: pdf))
    try edit.apply(in: db, forward: true)
    var stored = try XCTUnwrap(db.getCard(id: card.id))
    XCTAssertEqual(stored.highlightText, "Field")
    XCTAssertEqual(stored.highlightPicHash, card.highlightPicHash)
    XCTAssertEqual(passage(stored)?.lines, stored.highlightRects)
    stored.notesText = "Later comment"
    try db.updateCard(stored)
    var history = MapHistory()
    history.record(edit)
    _ = try history.reverse(redoing: false, db: db)
    let restored = try XCTUnwrap(db.getCard(id: card.id))
    XCTAssertEqual(restored.highlightRects, card.highlightRects)
    XCTAssertEqual(restored.startPos, card.startPos)
    XCTAssertEqual(restored.endPos, card.endPos)
    XCTAssertEqual(restored.highlightText, card.highlightText)
    XCTAssertEqual(restored.notesText, stored.notesText)
    XCTAssertEqual(passage(restored)?.lines, original.lines)
    _ = try history.reverse(redoing: true, db: db)
    XCTAssertEqual(try db.getCard(id: card.id)?.highlightRects, stored.highlightRects)
    XCTAssertEqual(try Data(contentsOf: url), bytes)
    stored.highlightPicHash = "replacement"
    try db.updateCard(stored)
    XCTAssertThrowsError(try history.reverse(redoing: false, db: db))
    var corrected = card
    corrected.highlightText = "Proofread scan"
    XCTAssertNil(passage(corrected))
    corrected.highlightText = ""
    XCTAssertNil(passage(corrected))
    XCTAssertNil(pages.resolvedTextLines[card.id])
  }

  private func averageColor(_ image: CGImage) -> [UInt8] {
    var pixel = [UInt8](repeating: 0, count: 4)
    pixel.withUnsafeMutableBytes { bytes in
      let context = CGContext(data: bytes.baseAddress, width: 1, height: 1, bitsPerComponent: 8,
        bytesPerRow: 4, space: CGColorSpaceCreateDeviceRGB(), bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue)!
      context.interpolationQuality = .high
      context.draw(image, in: CGRect(x: 0, y: 0, width: 1, height: 1))
    }
    return pixel
  }

  @MainActor func testLassoClipsImageTextAndHitAreaOnRotatedPages() async throws {
    let db = try Database(inMemory: true)
    let url = library.root.appending(path: "Lasso.pdf")
    try UIGraphicsPDFRenderer(bounds: CGRect(x: 0, y: 0, width: 400, height: 600)).writePDF(to: url) { ctx in
      ctx.beginPage()
      UIColor.red.setFill()
      ctx.fill(CGRect(x: 60, y: 80, width: 260, height: 80))
      for (word, x) in [("Inside", 72.0), ("Outside", 220.0)] {
        word.draw(at: CGPoint(x: x, y: 92), withAttributes: [.font: UIFont.systemFont(ofSize: 18)])
      }
    }
    let book = try await library.importSource(url, db: db)
    let topic = try XCTUnwrap(db.allTopics().first)
    let pages = Pages()
    pages.view.frame = CGRect(x: 0, y: 0, width: 500, height: 700)
    pages.show(book, library: library, cards: [])
    let page = try XCTUnwrap(pages.view.document?.page(at: 0))
    page.setBounds(CGRect(x: 20, y: 30, width: 350, height: 540), for: .cropBox)
    let loop = [CGPoint(x: 40, y: 540), CGPoint(x: 180, y: 540), CGPoint(x: 180, y: 390),
                CGPoint(x: 340, y: 390), CGPoint(x: 340, y: 300), CGPoint(x: 40, y: 300)]
    let inside = CGPoint(x: 100, y: 460), outside = CGPoint(x: 270, y: 460)
    XCTAssertNil(PDFCaptureRegion(page: page, lasso: [inside, CGPoint(x: 190, y: 460), outside]))
    XCTAssertNil(PDFCaptureRegion(page: page, lasso: [.zero] + loop))
    XCTAssertNil(PDFCaptureRegion(page: page, lasso: loop + [CGPoint(x: CGFloat.nan, y: 30)]))
    for rotation in [0, 90, 180, 270] {
      pages.mark([])
      page.rotation = rotation
      pages.view.layoutDocumentView()
      let region = try XCTUnwrap(PDFCaptureRegion(page: page, lasso: loop))
      let card = try region.excerpt(in: pages.view, book: book, topic: topic.id, library: library)
      try db.insertCard(card)
      let saved = try XCTUnwrap(db.getCard(id: card.id))
      XCTAssertEqual(saved.highlightText, "Inside")
      XCTAssertEqual(saved.highlightRects.first?.lassoPoints, loop)
      let path = try XCTUnwrap(library.imageURL(XCTUnwrap(saved.highlightPicHash)))
      let image = try XCTUnwrap(UIImage(contentsOfFile: path.path)?.cgImage)
      func pixel(_ point: CGPoint) throws -> [UInt8] {
        let frame = pages.view.convert(region.bounds, from: page)
        let p = pages.view.convert(point, from: page)
        let rect = CGRect(x: (p.x - frame.minX) / frame.width * CGFloat(image.width),
                          y: (p.y - frame.minY) / frame.height * CGFloat(image.height), width: 3, height: 3)
        return averageColor(try XCTUnwrap(image.cropping(to: rect)))
      }
      let color = try pixel(inside)
      XCTAssertGreaterThan(color[0], 180)
      XCTAssertLessThan(color[1], 50)
      XCTAssertEqual(try pixel(outside)[3], 0)
      pages.mark([saved])
      XCTAssertNil(pages.resolvedTextLines[saved.id])
      XCTAssertEqual(pages.hits(at: pages.view.convert(inside, from: page)), [saved.id])
      XCTAssertTrue(pages.hits(at: pages.view.convert(outside, from: page)).isEmpty)
    }

    let overlay = PDFCaptureOverlay(pdf: pages.view)
    overlay.isLasso = true
    var captures: [PDFCaptureRegion] = []
    overlay.save = { captures.append($0) }
    let points = loop.map { pages.view.convert($0, from: page) }
    let delta = CGPoint(x: points[1].x - points[0].x, y: points[1].y - points[0].y)
    for finish in [UIGestureRecognizer.State.cancelled, .ended] {
      overlay.drag(.began, at: points[1], translation: delta)
      for point in points.dropFirst(2) {
        overlay.drag(.changed, at: point, translation: .zero)
      }
      overlay.drag(finish, at: points[5], translation: .zero)
      XCTAssertEqual(captures.count, finish == .ended ? 1 : 0)
    }
    let savedLoop = try XCTUnwrap(captures.first?.lasso)
    XCTAssertEqual(savedLoop.count, loop.count)
    for (actual, expected) in zip(savedLoop, loop) {
      XCTAssertEqual(actual.x, expected.x, accuracy: 0.01)
      XCTAssertEqual(actual.y, expected.y, accuracy: 0.01)
    }
  }

  @MainActor func testInlineRectangleUsesDisplayedPageAndKeepsSourceAnchor() async throws {
    let db = try Database(inMemory: true)
    let url = library.root.appending(path: "Coordinate sample.pdf")
    try UIGraphicsPDFRenderer(bounds: CGRect(x: 0, y: 0, width: 400, height: 600)).writePDF(to: url) { ctx in
      ctx.beginPage()
      ctx.beginPage()
      UIColor.red.setFill()
      ctx.fill(CGRect(x: 60, y: 80, width: 100, height: 48))
      "Survey".draw(at: CGPoint(x: 72, y: 92), withAttributes: [.font: UIFont.systemFont(ofSize: 18)])
    }
    let book = try await library.importSource(url, db: db)
    let topic = try XCTUnwrap(db.allTopics().first)
    let pages = Pages()
    pages.view.frame = CGRect(x: 0, y: 0, width: 500, height: 700)
    pages.show(book, library: library, cards: [], page: 1)
    let page = try XCTUnwrap(pages.view.document?.page(at: 1))
    let a = CGPoint(x: 60, y: 472), b = CGPoint(x: 160, y: 520)
    page.setBounds(CGRect(x: 20, y: 30, width: 350, height: 540), for: .cropBox)
    let blue = CGRect(x: 170, y: 470, width: 64, height: 40)
    let annotation = PDFAnnotation(bounds: blue, forType: .square, withProperties: nil)
    annotation.interiorColor = .blue
    annotation.color = .blue
    page.addAnnotation(annotation)
    for rotation in [0, 90, 180, 270] {
      page.rotation = rotation
      pages.view.layoutDocumentView()
      let whole = pages.view.convert(page.bounds(for: .cropBox), from: page)
      let patch = pages.view.convert(CGRect(x: 60, y: 472, width: 100, height: 48), from: page)
      let selection = CGRect(x: (patch.minX - whole.minX) / whole.width, y: (patch.minY - whole.minY) / whole.height,
                             width: patch.width / whole.width, height: patch.height / whole.height)
      let preview = try XCTUnwrap(PDFCaptureRegion(page: page, selection: CropDrag.page, in: pages.view))
      let previewData = try preview.rendered(in: pages.view, density: 3)
      let scan = try preview.excerpt(in: pages.view, book: book, topic: topic.id, library: library,
                                     reviewed: (previewData, "Reviewed page"))
      XCTAssertTrue(scan.highlightRects.isEmpty)
      XCTAssertNil(scan.startPos)
      let crop = try XCTUnwrap(PDFCaptureRegion(page: page, selection: selection, in: pages.view))
      let pixels = try ImageExcerpt.cropped(XCTUnwrap(UIImage(data: previewData)?.cgImage), unitRect: selection)
      let reviewed = try crop.excerpt(in: pages.view, book: book, topic: topic.id, library: library,
                                      reviewed: (pixels, "Corrected wording"))
      let anchor = try XCTUnwrap(reviewed.highlightRects.first)
      XCTAssertEqual(anchor.page, 1)
      XCTAssertEqual(anchor.x, 60, accuracy: 0.01)
      XCTAssertEqual(anchor.y, 472, accuracy: 0.01)
      XCTAssertEqual(anchor.width, 100, accuracy: 0.01)
      XCTAssertEqual(anchor.height, 48, accuracy: 0.01)
      XCTAssertEqual(reviewed.highlightText, "Corrected wording")
      XCTAssertLessThan(averageColor(try XCTUnwrap(UIImage(data: pixels)?.cgImage))[1], 80)
      let region = try XCTUnwrap(PDFCaptureRegion(page: page, from: b, to: a))
      let card = try region.excerpt(in: pages.view, book: book, topic: topic.id, library: library)
      XCTAssertEqual(card.startPage, 1)
      XCTAssertEqual(card.highlightRects.first?.bounds, region.bounds)
      XCTAssertEqual(card.highlightText, "Survey")
      let imageURL = try XCTUnwrap(library.imageURL(XCTUnwrap(card.highlightPicHash)))
      let image = try XCTUnwrap(UIImage(contentsOfFile: imageURL.path)?.cgImage)
      let ratio = rotation % 180 == 0 ? 100.0 / 48 : 48.0 / 100
      XCTAssertEqual(Double(image.width) / Double(image.height), ratio, accuracy: 0.04)
      // A quarter-turn, vertical flip, or second crop-origin translation would sample white.
      let pixel = averageColor(image)
      XCTAssertGreaterThan(pixel[0], 140)
      XCTAssertLessThan(pixel[1], 80, "rotation " + String(rotation))
      let mark = try XCTUnwrap(PDFCaptureRegion(page: page, from: blue.origin, to: CGPoint(x: blue.maxX, y: blue.maxY)))
      let annotated = try mark.excerpt(in: pages.view, book: book, topic: topic.id, library: library)
      XCTAssertNil(HighlightPassage.imageTextLines(for: annotated, anchors: annotated.highlightRects, in: pages.view, book: book))
      let path = try XCTUnwrap(library.imageURL(XCTUnwrap(annotated.highlightPicHash)))
      let color = averageColor(try XCTUnwrap(UIImage(contentsOfFile: path.path)?.cgImage))
      XCTAssertGreaterThan(color[2], 180)
      XCTAssertLessThan(color[0], 50)
    }
    let clipped = try XCTUnwrap(PDFCaptureRegion(page: page, from: a, to: CGPoint(x: -200, y: -400)))
    XCTAssertEqual(clipped.bounds.origin, page.bounds(for: .cropBox).origin)
    XCTAssertNil(PDFCaptureRegion(page: page, from: .zero, to: a))
    XCTAssertNil(PDFCaptureRegion(page: page, from: a, to: a))
  }

  @MainActor func testPortableLibraryAndImageCrop() async throws {
    let db = try Database(inMemory: true)
    let book = try await library.importSource(samplePDF(), db: db)
    let topic = try XCTUnwrap(db.allTopics().first)
    let image = UIGraphicsImageRenderer(size: CGSize(width: 100, height: 80)).image { context in
      UIColor.red.setFill()
      context.fill(CGRect(x: 0, y: 0, width: 100, height: 80))
    }
    let cg = try XCTUnwrap(image.cgImage)
    let data = try ImageExcerpt.cropped(
      cg, unitRect: CGRect(x: 0.25, y: 0, width: 0.5, height: 0.5))
    XCTAssertEqual(UIImage(data: data)?.cgImage?.width, cg.width / 2)
    XCTAssertThrowsError(try ImageExcerpt.cropped(cg, unitRect: .zero))
    let key = try library.saveImage(data)
    let card = NoteCard(
      topicId: topic.id, bookMD5: book.md5, title: "Diagram", highlightPicHash: key)
    try db.insertCard(card)
    try db.recordCardReview(id: card.id, quality: 4)
    let (folder, missing) = try library.exportFolder(db: db, into: library.root)
    XCTAssertEqual(missing, 0)
    let destination = Library(id: UUID())
    defer { try? FileManager.default.removeItem(at: destination.root) }
    let (copy, unavailable) = try destination.importFolder(folder)
    XCTAssertEqual(unavailable, 0)
    XCTAssertEqual(PDFDocument(url: destination.source(book))?.pageCount, 2)
    XCTAssertEqual(try Data(contentsOf: XCTUnwrap(destination.imageURL(key))), data)
    XCTAssertEqual(try copy.getCard(id: card.id)?.highlightPicHash, key)
    XCTAssertTrue(try copy.dueCardsForTopic(id: topic.id).isEmpty)
    try copy.renameTopic(id: topic.id, newTitle: "Local only")
    XCTAssertEqual(try db.getTopic(id: topic.id)?.title, topic.title)
    XCTAssertThrowsError(try destination.importFolder(folder))
    XCTAssertTrue(FileManager.default.fileExists(atPath: destination.database.path))
  }

  func testTransferRejectsLinkedDatabase() throws {
    let folder = library.root.appending(path: "incoming")
    try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: false)
    let db = try Database(inMemory: true)
    try db.writeSnapshot(to: library.database)
    try FileManager.default.createSymbolicLink(
      at: folder.appending(path: "MarginGraph.sqlite"), withDestinationURL: library.database)
    let destination = Library(id: UUID())
    XCTAssertThrowsError(try destination.importFolder(folder))
    XCTAssertFalse(FileManager.default.fileExists(atPath: destination.root.path))
    XCTAssertNil(library.imageURL("../MarginGraph.sqlite"))
  }
}

extension StudyTests {
  func testNotebookExportBasename() {
    XCTAssertEqual(Topic(title: "Field notes").exportBasename, "Field notes")
    XCTAssertEqual(Topic(title: "  Lab/笔记 ").exportBasename, "Lab-笔记")
    XCTAssertEqual(Topic(title: "   ").exportBasename, "Notebook")
  }

  func testDeckExportAndMembership() throws {
    let db = try Database(inMemory: true)
    let topic = Topic(title: "Biology")
    try db.insertTopic(topic)
    let card = NoteCard(
      topicId: topic.id, highlightText: "A [cell]", notesText: "one\ntwo", startPage: 4)
    try db.insertCard(card)
    XCTAssertEqual(try db.searchCards(query: "cel").map(\.id), [card.id])
    let a = try db.createDeck(title: "First")
    let b = try db.createDeck(title: "Second")
    for deck in [a, b] { try db.addCardsToDeck(cardIds: [card.id], deckId: deck.id) }
    let cards = try db.cardsForDeck(deckId: a.id)
    XCTAssertEqual(
      AnkiExporter.export(cards: cards),
      "Front\tBack\tTags\tSourceBook\tPage\nA [...]\tA cell<br><br>one<br>two\t\t\t5\n")
    _ = try db.recordCardReview(id: card.id, quality: 4)
    try db.removeCardsFromDeck(cardIds: [card.id], deckId: a.id)
    XCTAssertTrue(try db.cardsForDeck(deckId: a.id).isEmpty)
    XCTAssertEqual(try db.cardsForDeck(deckId: b.id).map(\.id), [card.id])
    try db.deleteDeck(id: b.id)
    XCTAssertNotNil(try db.getCard(id: card.id))
    XCTAssertNotNil(try db.reviewItem(cardId: card.id))
  }
}

extension StudyTests {
  func testShelfDeletionRepairsSurvivingFolderInLegacyCycle() throws {
    let db = try Database(inMemory: true)
    var first = DocumentFolder(name: "First")
    let last = DocumentFolder(parentId: first.id, name: "Last")
    first.parentId = last.id
    try db.insertFolder(first)
    try db.insertFolder(last)
    let destination = try ShelfDeletion(folders: [first]).apply(to: db, current: first.id)
    XCTAssertEqual(destination, last.id)
    let survivor = try XCTUnwrap(db.allFolders().first)
    XCTAssertEqual(survivor.id, last.id)
    XCTAssertNil(survivor.parentId)
  }

  func testMixedShelfDeletionRollsBackAndPromotesOnlyRemainingItems() throws {
    let db = try Database(inMemory: true)
    let root = DocumentFolder(name: "Root")
    let parent = DocumentFolder(parentId: root.id, name: "Parent")
    let child = DocumentFolder(parentId: parent.id, name: "Child")
    let leaf = DocumentFolder(parentId: child.id, name: "Leaf")
    for folder in [root, parent, child, leaf] { try db.insertFolder(folder) }
    let book = Document(title: "Selected", filePath: "chosen.pdf", md5: "chosen", totalPages: 1, folderId: child.id)
    let kept = Document(title: "Keep", filePath: "kept.pdf", md5: "kept", totalPages: 1, folderId: child.id)
    for document in [book, kept] { try db.insertDocument(document) }
    let topic = Topic(title: "Selected", bookMD5List: [book.md5])
    try db.insertTopic(topic)
    let note = NoteCard(topicId: topic.id, bookMD5: book.md5, title: "Note")
    try db.insertCard(note)
    let request = ShelfDeletion(books: [book], folders: [parent, child], hidden: 1, batch: true)
    XCTAssertEqual(request.action, "Delete 3 Items")
    XCTAssertTrue(request.message.contains("1 selected item is hidden"))
    try db.execute("""
      CREATE TRIGGER prevent_folder_delete BEFORE DELETE ON document_folders
      WHEN old.id = '\(child.id.uuidString)' BEGIN SELECT RAISE(ABORT, 'reject'); END;
      """)
    XCTAssertThrowsError(try request.apply(to: db, current: child.id))
    XCTAssertEqual(try db.allFolders().count, 4)
    XCTAssertNotNil(try db.getCard(id: note.id))
    XCTAssertEqual(try db.getDocument(id: book.id)?.folderId, child.id)
    try db.execute("DROP TRIGGER prevent_folder_delete")
    try db.renameDocument(id: book.id, newTitle: "Changed")
    XCTAssertThrowsError(try request.apply(to: db, current: child.id))
    try db.renameDocument(id: book.id, newTitle: book.title)
    XCTAssertEqual(try request.apply(to: db, current: child.id), root.id)
    XCTAssertNil(try db.getTopic(id: topic.id))
    XCTAssertEqual(try db.allDocuments().map(\.id), [kept.id])
    XCTAssertEqual(try db.getDocument(id: kept.id)?.folderId, root.id)
    XCTAssertEqual(try FolderTree(db.allFolders()).parent(leaf.id), root.id)
  }

  func testAddShelfBooksIncludesNestedSelectionsOnceAndRestoresClosedTabs() throws {
    let db = try Database(inMemory: true)
    let parent = DocumentFolder(name: "Parent")
    let child = DocumentFolder(parentId: parent.id, name: "Child")
    for folder in [parent, child] { try db.insertFolder(folder) }
    let tree = FolderTree([parent, child])
    var nested = Document(title: "Nested", filePath: "nested.pdf", md5: "nested", totalPages: 1)
    nested.folderId = child.id
    var direct = Document(title: "Direct", filePath: "direct.pdf", md5: "direct", totalPages: 1)
    direct.folderId = parent.id
    let outside = Document(title: "Outside", filePath: "outside.pdf", md5: "outside", totalPages: 1)
    let books = [nested, direct, outside]
    for book in books { try db.insertDocument(book) }
    let items = FolderTree.Items(bookIDs: [direct.id], folderIDs: [parent.id, child.id])
    let selected = items.studyBooks(from: books, in: tree)
    XCTAssertEqual(selected.map(\.id), [direct.id, nested.id])
    XCTAssertEqual(FolderTree.Items.folder(parent.id).studyBooks(from: books, in: tree).count, 2)
    let id = try db.addShelfBooks(selected, to: nil, newTitle: "  Reading  ").id
    XCTAssertEqual(try db.getTopic(id: id)?.title, "Reading")
    XCTAssertEqual(try db.getTopic(id: id)?.lastDocumentMD5, direct.md5)
    try db.removeDocument(from: id, md5: nested.md5)
    XCTAssertEqual(try db.documentsForTopic(id: id).map(\.id), [direct.id])
    XCTAssertEqual(try db.addShelfBooks([nested, direct], to: id, newTitle: nil).id, id)
    XCTAssertEqual(try db.getTopic(id: id)?.lastDocumentMD5, nested.md5)
    XCTAssertEqual(try db.getTopic(id: id)?.bookMD5List, [direct.md5, nested.md5])
    XCTAssertEqual(Set(try db.documentsForTopic(id: id).map(\.id)), [direct.id, nested.id])
    let missing = Document(title: "Missing", filePath: "missing.pdf", md5: "missing", totalPages: 1)
    XCTAssertThrowsError(try db.addShelfBooks([outside, missing], to: id, newTitle: nil))
    XCTAssertThrowsError(try db.addShelfBooks([outside, missing], to: nil, newTitle: "Failed"))
    XCTAssertThrowsError(try db.addShelfBooks([], to: id, newTitle: nil))
    XCTAssertThrowsError(try db.addShelfBooks(selected, to: UUID(), newTitle: nil))
    XCTAssertThrowsError(try db.addShelfBooks(selected, to: nil, newTitle: "  "))
    XCTAssertEqual(try db.getTopic(id: id)?.bookMD5List, [direct.md5, nested.md5])
    XCTAssertEqual(try db.allTopics().count, 1)
  }

  func testShelfPickerGroupsChildrenWithParentsAndRetainsMalformedFolders() {
    let first = DocumentFolder(name: "A")
    let child = DocumentFolder(parentId: first.id, name: "Z")
    let last = DocumentFolder(parentId: UUID(), name: "B")
    let second = DocumentFolder(parentId: first.id, name: "Z2")
    let tenth = DocumentFolder(parentId: first.id, name: "Z10")
    let tree = FolderTree([tenth, child, last, first, second])
    XCTAssertEqual(tree.orderedFolders.map(\.name), ["A", "Z", "Z2", "Z10", "B"])
    XCTAssertEqual(tree.title(child.id), "A / Z")
    XCTAssertEqual(tree.title(last.id), "B")
    let root = Document(title: "Root", filePath: "root.pdf", md5: "A", totalPages: 1)
    var nested = Document(title: "Nested", filePath: "nested.pdf", md5: "B", totalPages: 1)
    nested.folderId = first.id
    let books = [root, nested]
    XCTAssertEqual(tree.counts(books: books), [first.id: 4])
    let same = FolderTree.Items(bookIDs: [nested.id], folderIDs: [child.id])
    XCTAssertEqual(same.locations(books: books, tree: tree), [first.id])
    let mixed = FolderTree.Items.books([root.id, nested.id])
    XCTAssertEqual(mixed.locations(books: books, tree: tree), [nil, first.id])
    XCTAssertEqual(FolderTree.Items.folder(last.id).locations(books: books, tree: tree), [nil])
  }

  private func droppedFile(_ bytes: Data, named name: String, type: UTType = .pdf,
                           delay: Double = 0) -> NSItemProvider {
    let provider = NSItemProvider()
    provider.suggestedName = name
    provider.registerDataRepresentation(forTypeIdentifier: type.identifier, visibility: .all) { finish in
      DispatchQueue.global().asyncAfter(deadline: .now() + delay) { finish(bytes, nil) }
      return nil
    }
    return provider
  }

  func testAppBundleIncludesPrimaryIcon() throws {
    let icons = try XCTUnwrap(Bundle.main.object(forInfoDictionaryKey: "CFBundleIcons") as? [String: Any])
    let primary = try XCTUnwrap(icons["CFBundlePrimaryIcon"] as? [String: Any])
    XCTAssertEqual(primary["CFBundleIconName"] as? String, "AppIcon")
    let files = try XCTUnwrap(primary["CFBundleIconFiles"] as? [String])
    XCTAssertTrue(files.contains { UIImage(named: $0, in: .main, compatibleWith: nil) != nil })
  }

  func testOpenInRegistersSupportedDocumentsWithoutClaimingOtherArchives() throws {
    let types = try XCTUnwrap(Bundle.main.object(forInfoDictionaryKey: "CFBundleDocumentTypes") as? [[String: Any]])
    XCTAssertEqual(Bundle.main.object(forInfoDictionaryKey: "LSSupportsOpeningDocumentsInPlace") as? Bool, true)
    let registered = types.flatMap { $0["LSItemContentTypes"] as? [String] ?? [] }
    XCTAssertTrue(types.allSatisfy { $0["CFBundleTypeRole"] as? String == "Viewer" && $0["LSHandlerRank"] as? String == "Alternate" })
    XCTAssertTrue(Set(registered).isDisjoint(with: [UTType.data.identifier, UTType.content.identifier,
                                                    UTType.zip.identifier, UTType.database.identifier]))
    XCTAssertFalse(IncomingDocument.openTypes.contains(.content))
    XCTAssertFalse(MobileEBook.importTypes.contains(.data))
    for ext in ["PDF", "epub", "md", "markdown", "txt", "rtf", "html", "xhtml", "webarchive", "docx",
                "cbz", "fb2", "zfb2", "mov", "mp3", "marginpkg", "marginnotes", "marginbackup", "marginbackupall"] {
      let url = library.root.appending(path: "New book." + ext)
      XCTAssertEqual(IncomingDocument(url), ext.hasPrefix("margin") ? .marginNote : .book, ext)
      let type: UTType
      if ext == "fb2" {
        type = try XCTUnwrap(UTType("org.fictionbook.fb2"))
        XCTAssertEqual(type.preferredFilenameExtension, ext)
        XCTAssertTrue(registered.contains(type.identifier))
        // The default data-constrained lookup can return a different type on a device.
        let fileType = try XCTUnwrap(UTType(filenameExtension: ext))
        for offered in [type, fileType] {
          XCTAssertTrue(MobileEBook.importTypes.contains(offered), "Files: \(offered)")
          XCTAssertTrue(IncomingDocument.openTypes.contains(offered), "Open Document: \(offered)")
          XCTAssertTrue(ShelfDrop.types.contains(offered), "Drop: \(offered)")
        }
      } else {
        type = try XCTUnwrap(UTType(filenameExtension: ext.lowercased(),
                                    conformingTo: ext == "marginbackupall" ? .package : .data), ext)
      }
      if ext == "marginbackupall" {
        XCTAssertEqual(type.identifier, "com.qreader.marginnote.marginbackupall")
        XCTAssertTrue(IncomingDocument.marginNoteImportTypes.contains(type))
        XCTAssertFalse(IncomingDocument.marginNoteImportTypes.contains(.folder))
        XCTAssertFalse(IncomingDocument.openTypes.contains(.package))
      }
      XCTAssertTrue(registered.compactMap { UTType($0) }.contains { type.conforms(to: $0) }, "\(ext) \(type)")
      XCTAssertTrue(IncomingDocument.openTypes.contains { type.conforms(to: $0) }, "Open Document: \(ext)")
    }
    for name in ["Database.sqlite", "Arbitrary.zip", "App.swift", "Book.pdf.exe"] {
      XCTAssertNil(IncomingDocument(library.root.appending(path: name)))
    }
    XCTAssertNil(IncomingDocument(try XCTUnwrap(URL(string: "https://example.org/Book.pdf"))))
  }

  @MainActor func testOpenInCoordinatesOriginalAndReopensWithoutMoving() async throws {
    let db = try Database(inMemory: true)
    let folder = DocumentFolder(name: "Reading")
    try db.insertFolder(folder)
    let source = try samplePDF(numbered: true)
    let original = try Data(contentsOf: source)
    let book = try await library.importSource(source, db: db, folder: folder.id)
    let unrelated = library.root.appending(path: "Inbox", directoryHint: .isDirectory)
    try FileManager.default.createDirectory(at: unrelated, withIntermediateDirectories: false)
    let other = unrelated.appending(path: "Renamed.PDF")
    try original.write(to: other)
    let existing = try await library.importSource(other, db: db)
    XCTAssertEqual(existing.id, book.id)
    XCTAssertEqual(existing.folderId, folder.id)
    XCTAssertEqual(try db.allTopics().count, 1)
    XCTAssertEqual(try Data(contentsOf: source), original)
    XCTAssertEqual(try Data(contentsOf: other), original)
    try FileManager.default.removeItem(at: other)
    XCTAssertEqual(try Data(contentsOf: library.source(book)), original)
    let directory = library.root.appending(path: "Folder.pdf")
    try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: false)
    let link = library.root.appending(path: "Alias.pdf")
    try FileManager.default.createSymbolicLink(at: link, withDestinationURL: source)
    let before = try FileManager.default.contentsOfDirectory(atPath: library.root.path).sorted()
    for invalid in [directory, link] {
      do {
        _ = try await library.importSource(invalid, db: db)
        XCTFail("Expected to reject " + invalid.lastPathComponent)
      } catch {}
    }
    XCTAssertEqual(try FileManager.default.contentsOfDirectory(atPath: library.root.path).sorted(), before)
    XCTAssertEqual(try db.allDocuments().count, 1)
  }

  @MainActor func testShelfDropOrdersFilesAndKeepsDuplicatesInTheirFolders() async throws {
    let db = try Database(inMemory: true)
    let folder = DocumentFolder(name: "Reading")
    try db.insertFolder(folder)
    let source = try samplePDF()
    let prior = try await library.importSource(source, db: db)
    let original = try Data(contentsOf: source)
    let numbered = try Data(contentsOf: samplePDF(numbered: true))
    let second = try Data(contentsOf: annotatedSample(source, in: library.root))
    let batch = ShelfDrop([
      droppedFile(numbered, named: "../Shoreline.pdf", delay: 0.2),
      droppedFile(original, named: "Already here.pdf"),
      droppedFile(Data("broken".utf8), named: "Broken.pdf"),
      droppedFile(second, named: "Comments"),
      droppedFile(numbered, named: "Copy.pdf")
    ])
    let report = await batch.apply(to: library, db: db, folder: folder.id, known: [prior.id])
    XCTAssertEqual(report.failures.count, 1, report.message ?? "")
    XCTAssertTrue(report.failures.first?.contains("Broken.pdf") == true)
    let added = try report.added.map { try XCTUnwrap(db.getDocument(id: $0)) }
    XCTAssertEqual(added.map(\.title), ["Shoreline", "Comments"])
    XCTAssertEqual(added.map(\.folderId), [folder.id, folder.id])
    XCTAssertEqual(try added.map { try Data(contentsOf: library.source($0)) }, [numbered, second])
    XCTAssertEqual(report.existing, [prior.id, try XCTUnwrap(added.first).id])
    XCTAssertNil(try db.getDocument(id: prior.id)?.folderId)
    XCTAssertEqual(try db.allTopics().count, 3)
    XCTAssertEqual(try db.allDocuments().count, 3)
    XCTAssertEqual(try Data(contentsOf: source), original)
  }

  @MainActor func testShelfDropAcceptsRegisteredFictionBookWithoutFilenameExtension() async throws {
    let db = try Database(inMemory: true)
    let bytes = try Data(contentsOf: sampleFictionBook(in: library.root, compressed: false))
    let source = library.root.appending(path: "payload")
    try bytes.write(to: source)
    let provider = NSItemProvider()
    provider.suggestedName = "Voyage"
    provider.registerFileRepresentation(forTypeIdentifier: "org.fictionbook.fb2", fileOptions: [], visibility: .all) {
      finish in
      finish(source, false, nil)
      return nil
    }
    let report = await ShelfDrop([provider]).apply(to: library, db: db, folder: nil, known: [])
    XCTAssertNil(report.message, report.message ?? "")
    let book = try XCTUnwrap(db.getDocument(id: XCTUnwrap(report.added.first)))
    XCTAssertEqual(book.title, "Atlas & Tide")
    XCTAssertEqual(book.documentType, "fb2")
    XCTAssertEqual(try Data(contentsOf: library.ebookSource(book)), bytes)
  }

  @MainActor func testShelfDropAcceptsFileURLsAndEbooksAndRejectsStaleDestinations() async throws {
    let db = try Database(inMemory: true)
    let url = try samplePDF()
    let original = try Data(contentsOf: url)
    let text = Data("Chapter I\n\nThe tide changed.".utf8)
    let batch = ShelfDrop([NSItemProvider(object: url as NSURL),
                           droppedFile(text, named: "Estuary.txt", type: .plainText)])
    let report = await batch.apply(to: library, db: db, folder: nil, known: [])
    XCTAssertNil(report.message, report.message ?? "")
    let added = try report.added.map { try XCTUnwrap(db.getDocument(id: $0)) }
    XCTAssertEqual(added.map(\.title), ["Field notes", "Estuary"])
    XCTAssertEqual(try Data(contentsOf: url), original)
    let ebook = try XCTUnwrap(added.last)
    XCTAssertEqual(try Data(contentsOf: library.ebookSource(ebook)), text)
    let before = try FileManager.default.contentsOfDirectory(atPath: library.root.path).sorted()
    let invalid = ShelfDrop([droppedFile(try Data(contentsOf: samplePDF(numbered: true)), named: "Page.pdf"),
                             NSItemProvider(object: library.root as NSURL),
                             NSItemProvider(object: URL(string: "https://example.org/book.pdf")! as NSURL)])
    let failure = await invalid.apply(to: library, db: db, folder: UUID(), known: Set(report.added))
    XCTAssertEqual(failure.failures.count, 3)
    XCTAssertTrue(failure.added.isEmpty)
    XCTAssertEqual(try FileManager.default.contentsOfDirectory(atPath: library.root.path).sorted(), before)
    XCTAssertEqual(try db.allDocuments().count, 2)
  }

  @MainActor func testFoldersPreserveSourcesAndPreventCycles() async throws {
    let db = try Database(inMemory: true)
    let parent = DocumentFolder(name: "Parent")
    let child = DocumentFolder(parentId: parent.id, name: "Child")
    let leaf = DocumentFolder(parentId: child.id, name: "Leaf")
    for folder in [parent, child, leaf] { try db.insertFolder(folder) }
    XCTAssertEqual(FolderTree(try db.allFolders()).title(leaf.id), "Parent / Child / Leaf")
    XCTAssertThrowsError(try FolderTree.Items.folder(parent.id).move(to: leaf.id, db: db))
    XCTAssertThrowsError(try FolderTree.Items.folder(child.id).move(to: child.id, db: db))
    let pdf = try samplePDF()
    do {
      _ = try await library.importSource(pdf, db: db, folder: UUID())
      XCTFail("Missing destination accepted")
    } catch { XCTAssertTrue(try db.allDocuments().isEmpty) }
    let book = try await library.importSource(pdf, db: db, folder: child.id)
    let duplicate = try await library.importSource(pdf, db: db, folder: parent.id)
    XCTAssertEqual(duplicate.folderId, child.id)
    let date = Date(timeIntervalSince1970: 1_700_000_000)
    try db.updateDocumentLastVisited(id: book.id, date: date)
    XCTAssertEqual(try db.getDocument(id: book.id)?.lastVisited, date)
    let data = try Data(contentsOf: library.source(book))
    let other = Document(title: "Other", filePath: "other.pdf", md5: "other", totalPages: 3)
    try db.insertDocument(other)
    let mixed = FolderTree.Items(bookIDs: [book.id, other.id], folderIDs: [child.id, leaf.id])
    XCTAssertThrowsError(try mixed.move(to: leaf.id, db: db))
    try mixed.move(to: nil, db: db)
    let moved = FolderTree(try db.allFolders())
    XCTAssertNil(moved.parent(child.id))
    XCTAssertEqual(moved.parent(leaf.id), child.id)
    XCTAssertEqual(try db.getDocument(id: book.id)?.folderId, child.id)
    try FolderTree.Items.folder(child.id).move(to: parent.id, db: db)
    try FolderTree.Items.books([book.id, other.id]).move(to: leaf.id, db: db)
    XCTAssertTrue(try db.allDocuments().allSatisfy { $0.folderId == leaf.id })
    try FolderTree.Items.folder(leaf.id).move(to: parent.id, db: db)
    try db.transaction { try db.deleteFolder(id: leaf.id) }
    XCTAssertTrue(try db.allDocuments().allSatisfy { $0.folderId == parent.id })
    XCTAssertEqual(try Data(contentsOf: library.source(book)), data)
    XCTAssertEqual(try db.allTopics().count, 1)
    try db.updateFolderParent(folderID: parent.id, parentID: child.id)
    let malformed = FolderTree(try db.allFolders())
    XCTAssertEqual(Set(malformed.orderedFolders.map(\.id)), [child.id, parent.id])
    XCTAssertTrue([parent.id, child.id].contains { malformed.parent($0) == nil })
    XCTAssertFalse(FolderTree.Items.folder(child.id).allows(parent.id, in: malformed))
    try FolderTree.Items.folder(parent.id).move(to: nil, db: db)
    XCTAssertEqual(FolderTree(try db.allFolders()).title(child.id), "Parent / Child")
  }
}

extension StudyTests {
  @MainActor func testMixedNoteStyles() async throws {
    var card = NoteCard(topicId: UUID(), title: "Mixed", notesText: "A🌿BC")
    let draft = NoteDraft(card: card)
    let storage = draft.view.textStorage
    storage.addAttribute(
      .font, value: UIFont.boldSystemFont(ofSize: 15),
      range: NSRange(location: 1, length: 2))
    storage.addAttribute(
      .font, value: UIFont.italicSystemFont(ofSize: 19),
      range: NSRange(location: 3, length: 1))
    let selection = NSRange(location: 1, length: 3)
    draft.view.selectedRange = selection
    draft.resize(by: 1)
    draft.toggleStrike()
    draft.color(.foregroundColor, .blue)
    draft.color(.backgroundColor, .yellow)
    XCTAssertEqual(draft.view.selectedRange, selection)
    try draft.apply(to: &card)
    let preview = MobileNoteText.preview(
      card.notesText, comments: try XCTUnwrap(card.richComments), compact: true)
    let rendered = try XCTUnwrap(preview)
    XCTAssertNil(rendered.attribute(.foregroundColor, at: 0, effectiveRange: nil))
    XCTAssertNil(rendered.attribute(.backgroundColor, at: 0, effectiveRange: nil))
    for (key, expected) in [(NSAttributedString.Key.foregroundColor, UIColor.blue),
                            (.backgroundColor, UIColor.yellow)] {
      let color = try XCTUnwrap(rendered.attribute(key, at: 1, effectiveRange: nil) as? UIColor)
      XCTAssertEqual(CIColor(color: color).red, CIColor(color: expected).red, accuracy: 0.01)
      XCTAssertEqual(CIColor(color: color).green, CIColor(color: expected).green, accuracy: 0.01)
      XCTAssertEqual(CIColor(color: color).blue, CIColor(color: expected).blue, accuracy: 0.01)
    }
    let saved = NoteDraft(card: card)
    XCTAssertFalse(saved.readOnly)
    let text = saved.view.textStorage
    XCTAssertEqual(text.string, "A🌿BC")
    for (index, size, trait) in [
      (1, 16, UIFontDescriptor.SymbolicTraits.traitBold), (3, 20, .traitItalic),
    ] {
      let attrs = text.attributes(at: index, effectiveRange: nil)
      let font = try XCTUnwrap(attrs[.font] as? UIFont)
      XCTAssertEqual(font.pointSize, CGFloat(size))
      XCTAssertTrue(font.fontDescriptor.symbolicTraits.contains(trait))
      XCTAssertEqual(attrs[.strikethroughStyle] as? Int, 1)
      XCTAssertNotNil(attrs[.foregroundColor])
      XCTAssertNotNil(attrs[.backgroundColor])
    }
    for index in [0, 4] {
      XCTAssertNil(text.attribute(.backgroundColor, at: index, effectiveRange: nil))
    }
    saved.view.selectedRange = selection
    saved.refreshStyle()
    saved.toggleStrike()
    saved.color(.backgroundColor, nil)
    XCTAssertNil(text.attribute(.backgroundColor, at: 1, effectiveRange: nil))
    XCTAssertFalse(saved.struck)
    let empty = NoteDraft(card: NoteCard(topicId: UUID(), title: "Empty"))
    empty.toggleStrike()
    XCTAssertEqual(empty.view.typingAttributes[.strikethroughStyle] as? Int, 1)
    XCTAssertFalse(empty.changed)
  }

  @MainActor func testFormattedNotesRoundTrip() throws {
    let db = try Database(inMemory: true)
    let topic = Topic(title: "Research")
    try db.insertTopic(topic)
    let fragment = NSAttributedString(
      string: "重点 🌿",
      attributes: [
        .font: UIFont.boldSystemFont(ofSize: 17), .underlineStyle: NSUnderlineStyle.single.rawValue,
      ])
    let block = try XCTUnwrap(FormattedNote.encode(fragment)?.first)
    var card = NoteCard(
      topicId: topic.id, title: "Review",
      notesText: "Before 重点 🌿\nBetween 重点 🌿 after", richComments: [block, block])
    let draft = NoteDraft(card: card)
    XCTAssertFalse(draft.readOnly)
    XCTAssertEqual(draft.view.text, card.notesText)
    try draft.apply(to: &card)
    XCTAssertEqual(card.richComments, [block, block])
    let range = (card.notesText as NSString).range(of: "Between")
    draft.view.textStorage.addAttribute(
      .font, value: UIFont.italicSystemFont(ofSize: 17), range: range)
    draft.textViewDidChange(draft.view)
    try draft.apply(to: &card)
    try db.insertCard(card)
    let loaded = try XCTUnwrap(db.getCard(id: card.id))
    XCTAssertEqual(try db.searchCards(query: "Between").map(\.id), [card.id])
    let sample = XCTAttachment(
      data: try XCTUnwrap(loaded.richComments?.first?.rtf), uniformTypeIdentifier: "public.rtf")
    sample.name = "Mobile formatted note"
    sample.lifetime = .keepAlways
    add(sample)
    let decoded = try FormattedNote.decode(loaded.notesText, try XCTUnwrap(loaded.richComments))
    XCTAssertEqual(decoded.string, "Before 重点 🌿\nBetween 重点 🌿 after")
    let italic = try XCTUnwrap(
      decoded.attribute(.font, at: range.location, effectiveRange: nil) as? UIFont)
    XCTAssertTrue(italic.fontDescriptor.symbolicTraits.contains(.traitItalic))
    let last = (decoded.string as NSString).range(of: "重点", options: .backwards).location
    let bold = try XCTUnwrap(decoded.attribute(.font, at: last, effectiveRange: nil) as? UIFont)
    XCTAssertTrue(bold.fontDescriptor.symbolicTraits.contains(.traitBold))
    XCTAssertEqual(decoded.attribute(.underlineStyle, at: last, effectiveRange: nil) as? Int, 1)
    draft.view.text = ""
    draft.textViewDidChange(draft.view)
    try draft.apply(to: &card)
    XCTAssertNil(card.richComments)
    XCTAssertTrue(card.notesText.isEmpty)
  }

  @MainActor func testUnsupportedNotesPreserveOriginal() throws {
    for raw in ["invalid", #"{\rtf1\ansi\trowd\cellx100 text\cell\row}"#, #"{\rtf1 other}"#] {
      let block = RichNoteComment(text: "text", rtf: Data(raw.utf8))
      var card = NoteCard(topicId: UUID(), notesText: "text", richComments: [block])
      let draft = NoteDraft(card: card)
      XCTAssertTrue(draft.readOnly)
      XCTAssertFalse(draft.view.isEditable)
      try draft.apply(to: &card)
      XCTAssertEqual(card.richComments, [block])
    }
    XCTAssertThrowsError(
      try FormattedNote.encode(NSAttributedString(attachment: NSTextAttachment())))
  }
}

extension StudyTests {
  @MainActor func testReadMacFormattedNote() throws {
    // Generated with AppKit NSAttributedString.rtf(from:documentAttributes:).
    let raw = #"""
      {\rtf1\ansi\ansicpg1252\cocoartf2822
      \cocoatextscaling0\cocoaplatform0{\fonttbl\f0\fnil\fcharset0 HelveticaNeue-Bold;}
      {\colortbl;\red255\green255\blue255;}
      {\*\expandedcolortbl;;}
      \pard\tx560\tx1120\tx1680\tx2240\tx2800\tx3360\tx3920\tx4480\tx5040\tx5600\tx6160\tx6720\pardirnatural\partightenfactor0

      \f0\b\fs32 \cf0 \ul \ulc0 Mac emphasis}
      """#
    let block = RichNoteComment(text: "Mac emphasis", rtf: Data(raw.utf8))
    var card = NoteCard(topicId: UUID(), notesText: block.text, richComments: [block])
    let draft = NoteDraft(card: card)
    XCTAssertFalse(draft.readOnly)
    let font = try XCTUnwrap(
      draft.view.textStorage.attribute(.font, at: 0, effectiveRange: nil) as? UIFont)
    XCTAssertTrue(font.fontDescriptor.symbolicTraits.contains(.traitBold))
    XCTAssertEqual(
      draft.view.textStorage.attribute(.underlineStyle, at: 0, effectiveRange: nil) as? Int, 1)
    try draft.apply(to: &card)
    XCTAssertEqual(card.richComments, [block])
  }
}

extension StudyTests {
  @MainActor func testHighlightJumpCentersScaledPaperAndPreparesRows() throws {
    let scene = try XCTUnwrap(UIApplication.shared.connectedScenes.compactMap { $0 as? UIWindowScene }.first)
    let window = UIWindow(windowScene: scene)
    window.rootViewController = UIViewController()
    window.isHidden = false
    defer { window.isHidden = true }
    let scroll = UIScrollView(frame: CGRect(x: 0, y: 0, width: 380, height: 310))
    window.rootViewController?.view.addSubview(scroll)
    let paper = MapPaperOrigin.PaperView(frame: CGRect(x: 190, y: 155, width: 18000, height: 22000))
    scroll.addSubview(paper)
    scroll.contentSize = CGSize(width: 18380, height: 22310)
    let position = MapScrollPosition()
    position.paper = paper
    let cards = (0..<567).map { NoteCard(topicId: UUID(), title: "Note " + String($0)) }
    let first = cards[10], second = cards[566]
    let frame = CGRect(x: 8410, y: 9170, width: 220, height: 570)
    XCTAssertFalse(position.jump(to: second))
    paper.frames = Dictionary(uniqueKeysWithValues: cards.enumerated().map { index, card in
      (card.id, CGRect(x: 50, y: index * 90, width: 220, height: 40))
    })
    paper.frames[second.id] = frame
    let neighbor = cards[565]
    paper.frames[neighbor.id] = frame.offsetBy(dx: 0, dy: 580)
    for scale: CGFloat in [0.35, 0.87, 1.25] {
      paper.mapScale = scale
      position.buffer.prepare([second.id], frames: paper.frames, viewport: scroll.bounds.size, scale: scale)
      XCTAssertTrue(position.buffer.prepared.contains(second.id))
      XCTAssertEqual(position.buffer.prepared.contains(neighbor.id), scale < 1)
      XCTAssertFalse(position.buffer.prepared.contains(first.id))
      XCTAssertTrue(position.jump(to: first))
      XCTAssertTrue(position.jump(to: second))
      XCTAssertEqual(position.centeredCard, second.id)
      XCTAssertEqual(scroll.bounds.midX, frame.midX * scale + paper.frame.minX, accuracy: 1)
      XCTAssertEqual(scroll.bounds.midY, frame.midY * scale + paper.frame.minY, accuracy: 1)
      XCTAssertEqual(position.origin.x, 190 - frame.midX * scale, accuracy: 1)
      XCTAssertEqual(position.origin.y, 155 - frame.midY * scale, accuracy: 1)
      XCTAssertTrue(position.buffer.region.contains(CGPoint(x: frame.midX, y: frame.midY)))
    }
    let projection = MobileMapProjection(cards, matches: [], freeform: false, extra: [:])
    paper.projection = projection
    paper.selection = first.id
    paper.mapScale = 1.04
    position.buffer.prepare([second.id], frames: paper.frames, viewport: scroll.bounds.size, scale: paper.mapScale)
    var commits = 0
    XCTAssertTrue(position.jump(to: second) { commits += 1 })
    XCTAssertEqual(position.presentingPassage, second.id)
    XCTAssertEqual(projection.focus[first.id]?.selected, false)
    XCTAssertEqual(projection.focus[second.id]?.selected, true)
    XCTAssertEqual(commits, 0)
    XCTAssertTrue(position.jump(to: first))
    position.finishPresentation()
    XCTAssertEqual(commits, 1)
    XCTAssertNil(position.presentingPassage)
    XCTAssertNil(projection.focus[first.id]?.selected)
    XCTAssertNil(projection.focus[second.id]?.selected)
    XCTAssertNil(position.buffer.heldViewport)
    position.buffer.prepare([], frames: paper.frames, viewport: scroll.bounds.size, scale: 1)
    XCTAssertTrue(position.buffer.prepared.isEmpty)
    paper.frames = paper.frames.mapValues { _ in frame }
    position.buffer.prepare([second.id], frames: paper.frames, viewport: scroll.bounds.size, scale: 1)
    XCTAssertTrue(position.buffer.prepared.isEmpty)
  }

  @MainActor func testColdJumpMountsVisibleNeighborsBeforeCommittingSelection() throws {
    let scene = try XCTUnwrap(UIApplication.shared.connectedScenes.compactMap { $0 as? UIWindowScene }.first)
    let window = UIWindow(windowScene: scene)
    window.rootViewController = UIViewController()
    window.isHidden = false
    defer { window.isHidden = true }
    let scroll = UIScrollView(frame: CGRect(x: 0, y: 0, width: 540, height: 640))
    window.rootViewController?.view.addSubview(scroll)
    let paper = MapPaperOrigin.PaperView(frame: CGRect(x: 280, y: 320, width: 30000, height: 50000))
    scroll.contentSize = CGSize(width: 30560, height: 50640)
    scroll.addSubview(paper)
    let position = MapScrollPosition()
    position.paper = paper
    let topic = UUID()
    var cards = (0..<567).map { NoteCard(topicId: topic, title: "Card " + String($0), highlightText: "Excerpt") }
    cards[311].notesText = "Keep this neighbor interactive"
    let projection = MobileMapProjection(cards, matches: [], freeform: false, extra: [:])
    paper.projection = projection
    paper.frames = Dictionary(uniqueKeysWithValues: cards.enumerated().map { index, card in
      (card.id, CGRect(x: (index % 16) * 300 + 1000, y: (index / 16) * 300 + 1000, width: 220, height: 244))
    })
    var committed: [UUID] = []
    var selected: UUID?, edited: UUID?
    let drag = MapDrag()
    paper.actions = .init(select: { selected = $0.id }, editTitle: { edited = $0.id }, drag: drag)
    for (index, scale) in [(310, 0.35), (33, 0.87), (482, 1.04)] {
      let card = cards[index]
      let frame = try XCTUnwrap(paper.frames[card.id])
      paper.mapScale = scale
      let viewport = CGRect(x: frame.midX - scroll.bounds.width / (2 * scale), y: frame.midY - scroll.bounds.height / (2 * scale),
                            width: scroll.bounds.width / scale, height: scroll.bounds.height / scale)
      let required = Set(paper.frames.compactMap { viewport.intersects($0.value) ? $0.key : nil })
      XCTAssertFalse(position.buffer.prepared.contains(card.id))
      var interactive: Set<UUID> = [card.id]
      if index == 310 {
        XCTAssertLessThanOrEqual(required.count, 48)
        interactive.insert(cards[311].id)
        let predicted = paper.anticipate(card.id, buffer: position.buffer)
        XCTAssertEqual(predicted, interactive)
        XCTAssertNil(position.presentingPassage)
        XCTAssertTrue(committed.isEmpty)
        position.buffer.priority = predicted
      }
      XCTAssertTrue(position.jump(to: card) { committed.append(card.id) })
      XCTAssertEqual(position.presentingPassage, card.id)
      XCTAssertEqual(projection.focus[card.id]?.selected, true)
      XCTAssertTrue(required.contains(card.id))
      let visible = required.filter { !position.buffer.region.intersects(paper.frames[$0]!) }
      XCTAssertEqual(position.buffer.priority, interactive)
      XCTAssertNil(paper.neighbors[card.id])
      XCTAssertEqual(position.buffer.priority.union(paper.neighbors.keys), visible)
      for (id, view) in paper.neighbors {
        let frame = try XCTUnwrap(paper.frames[id])
        let local = view.convert(view.bounds, to: paper)
        XCTAssertEqual(local.midX, frame.midX * scale, accuracy: 1)
        XCTAssertEqual(local.midY, frame.midY * scale, accuracy: 1)
        let part = scroll.bounds.intersection(view.frame)
        XCTAssertFalse(part.isEmpty)
        XCTAssertTrue(scroll.hitTest(CGPoint(x: part.midX, y: part.midY), with: nil) === view)
        XCTAssertTrue(view.accessibilityActivate())
        XCTAssertEqual(selected, id)
        XCTAssertTrue(view.editTitle())
        XCTAssertEqual(edited, id)
        XCTAssertGreaterThan(view.headerHeight, 0)
        XCTAssertTrue(view.interactions.contains { ($0 as? UIDragInteraction)?.isEnabled == true })
        let provider = try XCTUnwrap(view.branchProvider())
        XCTAssertTrue(provider.hasItemConformingToTypeIdentifier(MapDrag.type.identifier))
        drag.cancel()
      }
      XCTAssertEqual(scroll.bounds.midX, frame.midX * scale + paper.frame.minX, accuracy: 1)
    }
    position.finishPresentation()
    XCTAssertEqual(committed, [cards[310].id, cards[33].id, cards[482].id])
    XCTAssertTrue(position.buffer.priority.isEmpty)
    XCTAssertTrue(paper.neighbors.isEmpty)
    XCTAssertNil(position.presentingPassage)
    XCTAssertNil(position.buffer.heldViewport)
    position.buffer.priority = [cards[310].id]
    XCTAssertTrue(position.jump(to: cards[33]))
    XCTAssertTrue(position.buffer.priority.isEmpty)
  }

  func testPassagePreparationBatchesAndDropsStaleRows() {
    let buffer = MapRowBuffer()
    let ids = (0..<567).map { _ in UUID() }
    let frames = Dictionary(uniqueKeysWithValues: ids.enumerated().map { index, id in
      (id, CGRect(x: index * 200, y: 0, width: 180, height: 200))
    })
    let size = CGSize(width: 560, height: 640)
    func load(_ id: UUID) -> Bool {
      buffer.prepare([id], frames: frames, viewport: size, scale: 0.35, batch: 3)
    }
    XCTAssertFalse(load(ids[25]))
    XCTAssertEqual(buffer.prepared.count, 3)
    let first = buffer.prepared
    XCTAssertFalse(load(ids[325]))
    XCTAssertTrue(first.isDisjoint(with: buffer.prepared))
    for _ in 0..<4 { if load(ids[325]) { break } }
    XCTAssertTrue(load(ids[325]))
    XCTAssertTrue(buffer.prepared.contains(ids[325]))
    XCTAssertLessThanOrEqual(buffer.prepared.count, 12)
  }

  func testOverlappingPassagesCycleInNotebookOrder() throws {
    let topic = UUID()
    let line = HighlightRect(page: 409, x: 10, y: 30, width: 75, height: 20)
    let a = ExcerptSegment(rects: [line, line])
    let b = ExcerptSegment(rects: [line])
    let first = NoteCard(topicId: topic, excerptSegments: [a, b])
    let second = NoteCard(topicId: topic, highlightRects: [line])
    let cards = (0..<562).map { NoteCard(topicId: topic, startPage: $0 % 410) } + [first, second]
    func pick(_ current: PDFNoteHit? = nil, advance: Bool = true) throws -> PDFNoteHit {
      try XCTUnwrap(PDFNoteHit.pick(cards: cards, ids: [second.id, first.id], page: 409,
        point: CGPoint(x: 25, y: 32), tolerance: 5, selected: current?.card.id,
        passage: current?.segment, advance: advance))
    }
    let one = try pick()
    XCTAssertEqual(one.segment, a.id)
    let two = try pick(one)
    XCTAssertEqual(two.segment, b.id)
    XCTAssertEqual(try pick(two, advance: false).segment, b.id)
    let three = try pick(two)
    XCTAssertEqual(three.card.id, second.id)
    XCTAssertEqual(try pick(three).segment, a.id)
  }

  @MainActor func testPageCardsAndHighlightNavigation() async throws {
    let db = try Database(inMemory: true)
    let book = try await library.importSource(samplePDF(), db: db)
    let topic = try XCTUnwrap(db.allTopics().first)
    let pages = Pages()
    pages.view.frame = CGRect(x: 0, y: 0, width: 390, height: 640)
    pages.show(book, library: library, cards: [])
    let pdf = try XCTUnwrap(pages.view.document)
    let page = try XCTUnwrap(pdf.page(at: 1))
    let line = HighlightRect(page: 1, x: 32, y: 490, width: 170, height: 32)
    let invalid = HighlightRect(page: 55, x: 0, y: 0, width: 20, height: 10)
    var segmented = NoteCard(topicId: topic.id, bookMD5: book.md5, title: "Segments")
    segmented.excerptSegments = [ExcerptSegment(rects: [line, line, invalid])]
    let overlap = NoteCard(
      topicId: topic.id, bookMD5: book.md5, title: "Second",
      startPage: 1, highlightRects: [line])
    let image = NoteCard(topicId: topic.id, bookMD5: book.md5, title: "Diagram", startPage: 1)
    let other = NoteCard(topicId: topic.id, bookMD5: "other", startPage: 1, highlightRects: [line])
    let cards = [image, segmented, overlap, other]
    pages.mark(cards)
    XCTAssertEqual(page.annotations.count, 2)
    let unchanged = try XCTUnwrap(page.annotations.first { $0.contents == "MarginGraph-" + overlap.id.uuidString })
    let priorColor = unchanged.color
    pages.recolor(segmented.id, index: 4)
    XCTAssertTrue(page.annotations.contains { $0 === unchanged })
    XCTAssertEqual(unchanged.color, priorColor)
    XCTAssertEqual(page.annotations.first { $0 !== unchanged }?.color, palette(4).withAlphaComponent(0.65))
    XCTAssertEqual(
      pages.cardsOnPage(1, cards: cards).map(\.id), [overlap.id, segmented.id, image.id])
    XCTAssertTrue(pages.cardsOnPage(0, cards: cards).isEmpty)
    pages.reveal(segmented)
    XCTAssertEqual(pages.page, 1)
    pages.view.layoutIfNeeded()
    for zoom in [1.0, 1.7] {
      pages.view.scaleFactor = zoom
      pages.reveal(segmented)
      pages.view.layoutIfNeeded()
      let point = pages.view.convert(CGPoint(x: 80, y: 502), from: page)
      XCTAssertEqual(pages.hits(at: point), [segmented.id, overlap.id])
      XCTAssertTrue(pages.view.bounds.contains(point))
      XCTAssertLessThan(point.y, pages.view.bounds.midY, "Leave the passage readable below its first line")
      XCTAssertTrue(pages.hits(at: pages.view.convert(CGPoint(x: 80, y: 410), from: page)).isEmpty)
    }
    pages.mark([segmented])
    let point = pages.view.convert(CGPoint(x: 80, y: 502), from: page)
    XCTAssertEqual(pages.hits(at: point), [segmented.id])
    pages.mark([])
    XCTAssertTrue(pages.hits(at: point).isEmpty)
    XCTAssertTrue(page.annotations.isEmpty)
  }
}

extension StudyTests {
  @MainActor func testAutomaticHighlightOffersOnlyNewPDFs() async throws {
    let db = try Database(inMemory: true)
    let store = Store()
    store.library = library
    store.db = db
    let source = try samplePDF()
    let marked = try annotatedSample(source, in: library.root)
    let bytes = try Data(contentsOf: marked)
    let topic = Topic(title: "Existing study")
    try db.insertTopic(topic)
    func importBook(_ url: URL, replacing: Document? = nil) async throws -> (Document, Bool) {
      let finished = expectation(description: "Imported " + url.lastPathComponent)
      var result: (Document, Bool)?
      store.importDocument(url, replacing: replacing, topic: topic.id) { book, added in
        result = (book, added)
        finished.fulfill()
      }
      await fulfillment(of: [finished], timeout: 10)
      return try XCTUnwrap(result, store.error ?? "")
    }
    let (book, isNew) = try await importBook(marked)
    XCTAssertTrue(isNew)
    let importer = PDFImport()
    let offer = try await importer.preview(url: library.source(book), book: book, db: db, topicID: topic.id)
    XCTAssertEqual(offer.candidates.count, 2)
    XCTAssertTrue(try db.cardsForTopic(id: topic.id).isEmpty)
    let (same, duplicate) = try await importBook(marked)
    XCTAssertFalse(duplicate)
    XCTAssertEqual(same.id, book.id)
    try FileManager.default.removeItem(at: library.source(book))
    let (_, reconnected) = try await importBook(marked, replacing: book)
    XCTAssertFalse(reconnected)
    XCTAssertEqual(try Data(contentsOf: library.source(book)), bytes)
    let (plain, _) = try await importBook(source)
    let empty = try await importer.preview(url: library.source(plain), book: plain, db: db, topicID: topic.id)
    XCTAssertTrue(empty.candidates.isEmpty)
    let other = ["video", "audio", "epub", "markdown"].map {
      Document(title: $0, filePath: $0, md5: $0, totalPages: 0, documentType: $0)
    }
    XCTAssertNil(NewPDFs(library: library.id, added: other))
    let batch = try XCTUnwrap(NewPDFs(library: library.id, added: [book] + other + [plain]))
    XCTAssertEqual(batch.books.map(\.id), [book.id, plain.id])
    XCTAssertEqual(try db.allTopics().map(\.id), [topic.id])
  }

  @MainActor func testSourceMarkupAcrossInkReplacementRestoreAndRedo() async throws {
    let db = try Database(inMemory: true)
    let input = try annotatedSample(samplePDF(), in: library.root, consecutive: true)
    let original = try Data(contentsOf: input)
    let book = try await library.importSource(input, db: db)
    let importer = PDFImport()
    let draft = try await importer.preview(url: library.source(book), book: book, db: db)
    try draft.save(Set(draft.candidates.map(\.id)), to: db, merge: .native)
    var card = try XCTUnwrap(db.cardsForTopic(id: draft.topic.id).first)
    XCTAssertEqual(card.importedPDFMarks?.count, 2)
    card.notesText = "My edited notes"
    card.colorIndex = 4
    try db.updateCard(card)
    let pages = Pages()
    let stroke = InkStroke(points: [CGPoint(x: 30, y: 90), CGPoint(x: 180, y: 110)],
                           width: 3, color: .blue, marker: false)
    func check(_ current: Document, _ stage: String, ink: Bool) async throws {
      let cards = try db.cardsForTopic(id: draft.topic.id)
      var expected = card
      expected.importedPDFMarks = cards.first?.importedPDFMarks
      XCTAssertEqual(expected.importedPDFMarks?.count, 2, stage)
      XCTAssertEqual(cards, [expected], stage)
      pages.show(current, library: library, cards: cards)
      let page = try XCTUnwrap(pages.view.document?.page(at: 0))
      let visible = page.annotations.filter(\.shouldDisplay)
      XCTAssertEqual(visible.compactMap(InkStroke.identifier), ink ? [stroke.id] : [], stage)
      XCTAssertEqual(visible.filter { $0.type == "Underline" }.count, 0, stage)
      XCTAssertEqual(visible.filter { $0.type == "Highlight" }.map(\.color),
                     [palette(4).withAlphaComponent(0.65)], stage)
      let file = library.source(current)
      let native = try XCTUnwrap(PDFDocument(url: file)?.page(at: 0))
      XCTAssertEqual(native.annotations.filter { $0.shouldDisplay && $0.type == "Underline" }.count, 2, stage)
      let scan = try await importer.preview(url: file, book: current, db: db)
      XCTAssertEqual(scan.candidates.map(\.notesText), [], stage)
    }
    try await check(book, "Original", ink: false)
    let drawn = try InkEdit.save([.add(0, stroke)], book: book, library: library, db: db)
    try await check(drawn, "Ink", ink: true)

    let replacement = try roundedSample(input, in: library.root)
    try db.execute("""
      CREATE TRIGGER fail_version BEFORE UPDATE OF file_path ON documents
      BEGIN SELECT RAISE(ABORT, 'Simulated version write failure'); END
      """)
    XCTAssertThrowsError(try PendingPDF(book: drawn, library: library, action: .replace, url: replacement).apply(db: db))
    try db.execute("DROP TRIGGER fail_version")
    XCTAssertEqual(try db.getDocument(id: book.id)?.filePath, drawn.filePath)
    XCTAssertEqual(try db.getCard(id: card.id), card)
    let replaced = try PendingPDF(book: drawn, library: library, action: .replace, url: replacement).apply(db: db)
    try await check(replaced, "Replacement", ink: false)
    let restored = try PendingPDF(book: replaced, library: library, action: .restore,
                                  url: library.source(drawn)).apply(db: db)
    try await check(restored, "Restore", ink: true)
    let redone = try PendingPDF(book: restored, library: library, action: .redo,
                                url: library.source(replaced)).apply(db: db)
    try await check(redone, "Redo", ink: false)
    // A card sheet opened before the PDF round trip must keep the new
    // annotation identities when saving an unrelated edit.
    let revised = try XCTUnwrap(db.getCard(id: card.id))
    var pending = card
    pending.notesText = "Edited in the first window"
    let edit = try XCTUnwrap(db.transaction(immediate: true) {
      try MapCardEdit.save(pending, replacing: card, layer: nil, links: LinkDraft(card: card, links: []),
                           deck: nil, in: db)
    })
    XCTAssertEqual(edit.after.importedPDFMarks, revised.importedPDFMarks)
    XCTAssertEqual(edit.after.notesText, pending.notesText)
    XCTAssertEqual(try Data(contentsOf: library.source(book)), original)
    XCTAssertEqual(try Data(contentsOf: input), original)
  }

  @MainActor func testSourceMarkupPreservesChangedAndAmbiguousMarks() async throws {
    let db = try Database(inMemory: true)
    let input = try annotatedSample(samplePDF(), in: library.root, consecutive: true)
    let book = try await library.importSource(input, db: db)
    let importer = PDFImport()
    let draft = try await importer.preview(url: library.source(book), book: book, db: db)
    let encoder = JSONEncoder()
    encoder.outputFormatting = .sortedKeys
    let old = try draft.candidates.enumerated().map { index, mark in
      var bytes = try encoder.encode(mark.highlightRects)
      bytes.append(contentsOf: mark.notesText.utf8)
      return (index == 0 ? "" : "0:") + Data(SHA256.hash(data: bytes)).base64EncodedString()
    }
    try draft.save(Set(draft.candidates.map(\.id)), to: db, merge: .native)
    var card = try XCTUnwrap(db.cardsForTopic(id: draft.topic.id).first)
    card.importedPDFMarks = old
    card.notesText = "Revised comments"
    try db.updateCard(card)
    var other = NoteCard(topicId: draft.topic.id, bookMD5: "unrelated", title: "Other")
    other.importedPDFMarks = old
    try db.insertCard(other)
    // Compare persisted snapshots. Converting Date to SQLite epoch seconds
    // can round the sub-microsecond part of a newly created timestamp.
    let unrelated = try XCTUnwrap(db.getCard(id: other.id))
    XCTAssertEqual(unrelated.importedPDFMarks, old)
    let previous = try await importer.preview(url: library.source(book), book: book, db: db)
    XCTAssertTrue(previous.candidates.isEmpty)
    let pdf = try XCTUnwrap(PDFDocument(url: input))
    let page = try XCTUnwrap(pdf.page(at: 0))
    let first = try XCTUnwrap(page.annotations.first { $0.contents == "First comment" })
    let bounds = first.bounds
    first.bounds = first.bounds.offsetBy(dx: 1, dy: 0)
    let second = try XCTUnwrap(page.annotations.first { $0.contents == "Second comment" })
    second.contents = "New comment"
    let url = library.root.appending(path: "Changed.pdf")
    XCTAssertTrue(pdf.write(to: url))
    let replacement = try PendingPDF(book: book, library: library, action: .replace, url: url).apply(db: db)
    XCTAssertEqual(try db.getCard(id: card.id), card)
    XCTAssertEqual(try db.getCard(id: other.id), unrelated)
    let revised = try await importer.preview(url: library.source(replacement), book: replacement, db: db)
    XCTAssertEqual(Set(revised.candidates.map(\.notesText)), ["First comment", "New comment"])
    let pages = Pages()
    pages.show(replacement, library: library, cards: [card])
    let visible = try XCTUnwrap(pages.view.document?.page(at: 0)).annotations.filter(\.shouldDisplay)
    XCTAssertEqual(visible.filter { $0.type == "Underline" }.count, 2)
    let restored = try PendingPDF(book: replacement, library: library, action: .restore,
                                  url: library.source(book)).apply(db: db)
    let again = try await importer.preview(url: library.source(restored), book: restored, db: db)
    XCTAssertTrue(again.candidates.isEmpty)

    // Two equally close matches must not be silently assigned to the card.
    let near = [-0.003, 0.003].map { offset in
      let mark = PDFAnnotation(bounds: bounds.offsetBy(dx: offset, dy: 0), forType: .underline, withProperties: nil)
      mark.contents = first.contents
      page.addAnnotation(mark)
      return mark
    }
    XCTAssertTrue(pdf.write(to: url))
    let ambiguous = try PendingPDF(book: restored, library: library, action: .replace, url: url).apply(db: db)
    XCTAssertEqual(try db.getCard(id: card.id), card)
    let choices = try await importer.preview(url: library.source(ambiguous), book: ambiguous, db: db)
    XCTAssertEqual(choices.candidates.count, 4)
    let base = try PendingPDF(book: ambiguous, library: library, action: .restore,
                              url: library.source(book)).apply(db: db)
    page.removeAnnotation(near[0])
    XCTAssertTrue(pdf.write(to: url))
    let unique = try PendingPDF(book: base, library: library, action: .replace, url: url).apply(db: db)
    let remaining = try await importer.preview(url: library.source(unique), book: unique, db: db)
    XCTAssertEqual(remaining.candidates.count, 2)
    XCTAssertEqual(Set(remaining.candidates.map(\.notesText)), ["First comment", "New comment"])
    XCTAssertEqual(try db.getCard(id: other.id), unrelated)
    let updated = try XCTUnwrap(db.getCard(id: card.id)?.importedPDFMarks)
    XCTAssertNotEqual(updated.first, old.first)
    XCTAssertEqual(updated.last, old.last)
  }

  @MainActor func testSourceMarkupOnlyHidesImportedMarksAndRestoresOnRemoval() async throws {
    let db = try Database(inMemory: true)
    let source = try annotatedSample(samplePDF(), in: library.root, consecutive: true)
    let bytes = try Data(contentsOf: source)
    let book = try await library.importSource(source, db: db)
    let url = library.source(book)
    let importer = PDFImport()
    let draft = try await importer.preview(url: url, book: book, db: db)
    let first = try XCTUnwrap(draft.candidates.first)
    try draft.save([first.id], to: db)
    var saved = try XCTUnwrap(db.getCard(id: first.id))
    XCTAssertEqual(saved.importedPDFMarks?.count, 1)
    let pages = Pages()
    pages.show(book, library: library, cards: [])
    let pdf = try XCTUnwrap(pages.view.document)
    let page = try XCTUnwrap(pdf.page(at: 0))
    let selected = try XCTUnwrap(page.annotations.first { $0.contents == "First comment" })
    let skipped = try XCTUnwrap(page.annotations.first { $0.contents == "Second comment" })
    let printable = selected.shouldPrint
    XCTAssertTrue(selected.shouldDisplay && skipped.shouldDisplay)
    pages.mark([saved])
    XCTAssertFalse(selected.shouldDisplay)
    XCTAssertFalse(selected.shouldPrint)
    XCTAssertTrue(skipped.shouldDisplay)
    pages.recolor(saved.id, index: 4)
    XCTAssertFalse(selected.shouldDisplay)
    let visible = page.annotations.filter { $0.shouldDisplay }
    XCTAssertEqual(visible.count, 2)
    XCTAssertEqual(visible.first { $0.type == "Highlight" }?.color, palette(4).withAlphaComponent(0.65))
    let share = library.root.appending(path: "Highlighted.pdf")
    XCTAssertTrue(pdf.write(to: share))
    let copy = try XCTUnwrap(PDFDocument(url: share))
    let exported = try XCTUnwrap(copy.page(at: 0)).annotations
    XCTAssertEqual(exported.filter { $0.shouldDisplay }.count, 2)
    XCTAssertTrue(exported.contains { $0.contents == "Second comment" && $0.shouldDisplay })

    // A comment edit and a passage move must not expose or reimport the
    // original, even when the new coordinates are on a different page.
    saved.notesText = "Revised"
    saved.highlightRects[0].page = 1
    saved.startPage = 1
    saved.endPage = 1
    try db.updateCard(saved)
    pages.show(book, library: library, cards: [saved])
    XCTAssertEqual(selected.shouldPrint, printable)
    XCTAssertTrue(selected.shouldDisplay)
    let reloaded = try XCTUnwrap(pages.view.document?.page(at: 0))
    let moved = try XCTUnwrap(reloaded.annotations.first { $0.contents == "First comment" })
    XCTAssertFalse(moved.shouldDisplay)
    let rescan = try await importer.preview(url: url, book: book, db: db)
    XCTAssertEqual(rescan.candidates.map(\.notesText), ["Second comment"])
    pages.mark([])
    XCTAssertTrue(moved.shouldDisplay)
    XCTAssertEqual(moved.shouldPrint, printable)
    var other = saved
    other.bookMD5 = "other"
    pages.mark([other])
    XCTAssertTrue(moved.shouldDisplay)
    XCTAssertEqual(try Data(contentsOf: url), bytes)
    XCTAssertEqual(try Data(contentsOf: source), bytes)
  }

  @MainActor func testSourceMarkupMatchesLegacyAndMergedMarksWithoutHidingNeighbours() async throws {
    let db = try Database(inMemory: true)
    let file = try annotatedSample(samplePDF(), in: library.root, consecutive: true)
    let book = try await library.importSource(file, db: db)
    let draft = try await PDFImport().preview(url: library.source(book), book: book, db: db)
    let pages = Pages()
    pages.show(book, library: library, cards: [])
    let page = try XCTUnwrap(pages.view.document?.page(at: 0))
    let first = try XCTUnwrap(page.annotations.first { $0.contents == "First comment" })
    let second = try XCTUnwrap(page.annotations.first { $0.contents == "Second comment" })
    let adjacent = PDFAnnotation(bounds: first.bounds, forType: .highlight, withProperties: nil)
    adjacent.contents = "Someone else's comment"
    page.addAnnotation(adjacent)
    let invisible = PDFAnnotation(bounds: first.bounds, forType: .highlight, withProperties: nil)
    invisible.contents = first.contents
    invisible.shouldDisplay = false
    page.addAnnotation(invisible)
    var legacy = try XCTUnwrap(draft.candidates.first)
    legacy.importedPDFMarks = nil
    pages.mark([legacy])
    XCTAssertFalse(first.shouldDisplay)
    XCTAssertTrue(second.shouldDisplay)
    XCTAssertTrue(adjacent.shouldDisplay)
    for mode in [PDFImport.Merge.native, .areas] {
      var joined = try XCTUnwrap(draft.cards(Set(draft.candidates.map(\.id)), merge: mode).first)
      // Simulate a merged card saved before page prefixes were added.
      joined.importedPDFMarks = joined.importedPDFMarks?.map { String($0.split(separator: ":").last!) }
      pages.mark([joined])
      XCTAssertFalse(first.shouldDisplay || second.shouldDisplay)
      XCTAssertTrue(adjacent.shouldDisplay)
      pages.mark([])
      XCTAssertTrue(first.shouldDisplay && second.shouldDisplay)
      XCTAssertFalse(invisible.shouldDisplay)
    }
  }

  @MainActor func testMergePDFHighlightsPreservesCommentsAndSkipsOriginalMarks() async throws {
    let url = try annotatedSample(samplePDF(), in: library.root, consecutive: true)
    let original = try Data(contentsOf: url)
    for mode in [PDFImport.Merge.separate, .native, .areas] {
      let db = try Database(inMemory: true)
      let book = Document(title: "Annotated", filePath: url.lastPathComponent, md5: "source", totalPages: 2)
      try db.insertDocument(book)
      let importer = PDFImport()
      let draft = try await importer.preview(url: url, book: book, db: db)
      let ids = Set(draft.candidates.map(\.id))
      XCTAssertEqual(draft.candidates.map(\.highlightText), ["Field", "notes"])
      XCTAssertTrue(draft.canMerge(ids))
      let first = try XCTUnwrap(draft.candidates.first)
      XCTAssertFalse(draft.canMerge([first.id]))
      XCTAssertEqual(try draft.cards([first.id], merge: mode), [first])
      try draft.save(ids, to: db, merge: mode)
      let saved = try db.cardsForTopic(id: draft.topic.id)
      XCTAssertEqual(saved.count, mode == .separate ? 2 : 1)
      if mode != .separate {
        var card = try XCTUnwrap(saved.first)
        XCTAssertEqual(card.highlightText, "Field notes")
        XCTAssertEqual(card.notesText, "First comment\n\nSecond comment")
        XCTAssertEqual(card.highlightRects.count, mode == .native ? 1 : 2)
        XCTAssertEqual(card.excerptSegments.map(\.text), mode == .native ? [] : ["Field", "notes"])
        XCTAssertEqual(card.importedPDFMarks?.count, 2)
        card.notesText = "My revision"
        try db.updateCard(card)
        let edited = try XCTUnwrap(PDFDocument(url: url))
        let page = try XCTUnwrap(edited.page(at: 0))
        let mark = try XCTUnwrap(page.annotations.first { $0.contents == "Second comment" })
        mark.contents = "New annotation"
        let found = try PDFImport.extract(edited, topic: draft.topic.id, hash: book.md5, cards: [card])
        XCTAssertEqual(found.map(\.notesText), ["New annotation"])
      }
      let repeatScan = try await importer.preview(url: url, book: book, db: db, topicID: draft.topic.id)
      XCTAssertTrue(repeatScan.candidates.isEmpty)
      for card in saved { try db.deleteCard(id: card.id) }
      let afterDelete = try await importer.preview(url: url, book: book, db: db)
      XCTAssertEqual(afterDelete.candidates.count, 2)
      XCTAssertEqual(try Data(contentsOf: url), original)
    }
  }

  @MainActor func testMergePDFHighlightsStopsAtGapsAndDifferentPens() async throws {
    let db = try Database(inMemory: true)
    let url = library.root.appending(path: "Consecutive.pdf")
    let book = Document(title: "Consecutive", filePath: url.lastPathComponent, md5: "source", totalPages: 2)
    try db.insertDocument(book)
    let pdf = try XCTUnwrap(PDFDocument(url: samplePDF()))
    let page = try XCTUnwrap(pdf.page(at: 0))
    for word in ["sentence,", "Select", "a", "then", "Excerpt"] {
      let text = try XCTUnwrap(pdf.findString(word, withOptions: []).first)
      let r = text.bounds(for: page)
      let mark = PDFAnnotation(bounds: r, forType: .underline, withProperties: nil)
      mark.color = word == "then" || word == "Excerpt" ? .blue : .green
      mark.contents = word
      page.addAnnotation(mark)
    }
    XCTAssertTrue(pdf.write(to: url))
    let draft = try await PDFImport().preview(url: url, book: book, db: db)
    XCTAssertEqual(draft.candidates.map(\.notesText), ["Select", "a", "sentence,", "then", "Excerpt"])
    let all = Set(draft.candidates.map(\.id))
    XCTAssertTrue(draft.canMerge(all))
    let groups = try draft.cards(all, merge: .areas)
    XCTAssertEqual(groups.map(\.notesText), ["Select\n\na\n\nsentence,", "then", "Excerpt"])
    let subset = Set(draft.candidates.filter { $0.notesText != "a" }.map(\.id))
    XCTAssertFalse(draft.canMerge(subset))
    XCTAssertEqual(try draft.cards(subset, merge: .native).count, 4)
    let middle = try XCTUnwrap(draft.candidates.first { $0.notesText == "a" })
    try draft.save([middle.id], to: db)
    let rescan = try await PDFImport().preview(url: url, book: book, db: db)
    XCTAssertFalse(rescan.canMerge(Set(rescan.candidates.map(\.id))))
  }

  @MainActor func testShelfHighlightPreviewDefersNotebookAndRollsBackFailedImport() async throws {
    let db = try Database(inMemory: true)
    let url = try annotatedSample(samplePDF(), in: library.root)
    let original = try Data(contentsOf: url)
    let book = Document(title: "Annotated", filePath: url.lastPathComponent, md5: "source", totalPages: 2)
    try db.insertDocument(book)
    let importer = PDFImport()
    let draft = try await importer.preview(url: url, book: book, db: db)
    XCTAssertTrue(draft.create)
    XCTAssertEqual(draft.candidates.map(\.notesText), ["First comment", "Second comment"])
    try draft.save([], to: db)
    XCTAssertTrue(try db.allTopics().isEmpty)
    try db.execute("""
      CREATE TRIGGER reject_second BEFORE INSERT ON cards
      WHEN new.notes_text = 'Second comment' BEGIN SELECT RAISE(ABORT, 'reject'); END;
      """)
    XCTAssertThrowsError(try draft.save(Set(draft.candidates.map(\.id)), to: db))
    XCTAssertTrue(try db.allTopics().isEmpty)
    XCTAssertTrue(try db.cardsForDocument(md5: book.md5).isEmpty)
    try db.execute("DROP TRIGGER reject_second")
    try draft.save([draft.candidates[0].id], to: db)
    XCTAssertEqual(try db.getTopic(id: draft.topic.id)?.lastDocumentMD5, book.md5)
    XCTAssertThrowsError(try draft.save([draft.candidates[1].id], to: db))
    let remaining = try await importer.preview(url: url, book: book, db: db)
    XCTAssertEqual(remaining.topic.id, draft.topic.id)
    XCTAssertEqual(remaining.candidates.map(\.notesText), ["Second comment"])
    let selection = Set(remaining.candidates.map(\.id))
    try remaining.save(selection, to: db)
    XCTAssertThrowsError(try remaining.save(selection, to: db))
    let final = try await importer.preview(url: url, book: book, db: db)
    XCTAssertTrue(final.candidates.isEmpty)
    XCTAssertEqual(try db.allTopics().count, 1)
    XCTAssertEqual(try db.cardsForTopic(id: draft.topic.id).count, 2)
    XCTAssertEqual(try Data(contentsOf: url), original)
  }

  @MainActor func testShelfHighlightDestinationRespectsClosedBooksAndExplicitReader() async throws {
    let db = try Database(inMemory: true)
    let url = try annotatedSample(samplePDF(), in: library.root)
    let book = Document(title: "Reading", filePath: url.lastPathComponent, md5: "source", totalPages: 2)
    try db.insertDocument(book)
    let excluded = Topic(title: "Closed", bookMD5List: [book.md5])
    let named = Topic(title: "Reading")
    for topic in [excluded, named] { try db.insertTopic(topic) }
    try db.insertCard(NoteCard(topicId: excluded.id, bookMD5: book.md5, title: "Detached"))
    try db.removeDocument(from: excluded.id, md5: book.md5)
    let importer = PDFImport()
    let shelf = try await importer.preview(url: url, book: book, db: db)
    XCTAssertEqual(shelf.topic.id, named.id)
    XCTAssertEqual(try db.getTopic(id: named.id)?.bookMD5List, [])
    try shelf.save(Set(shelf.candidates.map(\.id)), to: db)
    XCTAssertEqual(try db.getTopic(id: named.id)?.bookMD5List, [book.md5])
    XCTAssertEqual(try db.getTopic(id: excluded.id)?.bookMD5List, [])
    let reader = Topic(title: "Separate project", bookMD5List: [book.md5])
    try db.insertTopic(reader)
    let explicit = try await importer.preview(url: url, book: book, db: db, topicID: reader.id)
    XCTAssertEqual(explicit.topic.id, reader.id)
    XCTAssertEqual(explicit.candidates.count, 2)
    try db.deleteTopic(id: reader.id)
    XCTAssertThrowsError(try explicit.save(Set(explicit.candidates.map(\.id)), to: db))
    XCTAssertEqual(try db.cardsForTopic(id: named.id).count, 2)
  }

  @MainActor func testImportDisjointPDFLinesAndNotes() async throws {
    let url = library.root.appending(path: "lines.pdf")
    let renderer = UIGraphicsPDFRenderer(bounds: CGRect(x: 0, y: 0, width: 420, height: 590))
    let data = renderer.pdfData { context in
      context.beginPage()
      for (index, text) in ["First passage", "Unrelated material", "Last passage"].enumerated() {
        text.draw(
          at: CGPoint(x: 55, y: 85 + index * 58),
          withAttributes: [.font: UIFont.systemFont(ofSize: 20)])
      }
    }
    let pdf = try XCTUnwrap(PDFDocument(data: data))
    let page = try XCTUnwrap(pdf.page(at: 0))
    let first = try XCTUnwrap(pdf.findString("First passage", withOptions: []).first).bounds(
      for: page)
    let last = try XCTUnwrap(pdf.findString("Last passage", withOptions: []).first).bounds(
      for: page)
    let bounds = first.union(last)
    let mark = PDFAnnotation(bounds: bounds, forType: .highlight, withProperties: nil)
    mark.color = .green
    mark.contents = "Keep these"
    mark.quadrilateralPoints = [last, first].flatMap { line -> [NSValue] in
      let r = line.offsetBy(dx: -bounds.minX, dy: -bounds.minY)
      return [
        CGPoint(x: r.minX, y: r.maxY), CGPoint(x: r.maxX, y: r.maxY),
        CGPoint(x: r.minX, y: r.minY), CGPoint(x: r.maxX, y: r.minY),
      ].map { NSValue(cgPoint: $0) }
    }
    page.addAnnotation(mark)
    let sticky = PDFAnnotation(
      bounds: CGRect(x: 30, y: 40, width: 20, height: 20), forType: .text, withProperties: nil)
    sticky.contents = "Review later"
    page.addAnnotation(sticky)
    XCTAssertTrue(pdf.write(to: url))
    let original = try Data(contentsOf: url)
    let topic = UUID()
    let scan = PDFImport()
    let cards = try await scan.scan(url: url, topic: topic, hash: "book", cards: [])
    XCTAssertEqual(cards.count, 2)
    let excerpt = try XCTUnwrap(cards.first { $0.notesText == "Keep these" })
    XCTAssertEqual(excerpt.highlightText, "First passage\nLast passage")
    XCTAssertEqual(excerpt.highlightRects.count, 2)
    XCTAssertEqual(excerpt.colorIndex, 1)
    let note = try XCTUnwrap(cards.first { $0.notesText == "Review later" })
    XCTAssertEqual(note.startPage, 0)
    XCTAssertTrue(note.highlightRects.isEmpty)
    let db = try Database(inMemory: true)
    try db.insertTopic(Topic(id: topic, title: "Import"))
    try db.insertCard(excerpt)
    let saved = try XCTUnwrap(db.getCard(id: excerpt.id))
    let remaining = try await scan.scan(url: url, topic: topic, hash: "book", cards: [saved])
    XCTAssertEqual(remaining.map(\.notesText), ["Review later"])
    let repeated = try await scan.scan(url: url, topic: topic, hash: "book", cards: [saved, note])
    XCTAssertTrue(repeated.isEmpty)
    let reopened = try XCTUnwrap(PDFDocument(url: url))
    let storedMark = try XCTUnwrap(
      reopened.page(at: 0)?.annotations.first { $0.type == "Highlight" })
    let r = storedMark.bounds
    var legacy = saved
    legacy.importedPDFMarks = nil
    legacy.highlightRects = [
      HighlightRect(page: 0, x: r.minX, y: r.minY, width: r.width, height: r.height)
    ]
    let reader = PDFView()
    reader.document = reopened
    let markup = PDFImport.SourceMarkup()
    let stickyNote = try XCTUnwrap(reopened.page(at: 0)?.annotations.first { $0.type == "Text" })
    for version in [saved, legacy] {
      markup.update([version, note], in: reader)
      XCTAssertFalse(storedMark.shouldDisplay)
      XCTAssertTrue(stickyNote.shouldDisplay)
      markup.update([], in: reader)
      XCTAssertTrue(storedMark.shouldDisplay)
    }
    markup.reset(in: reader)
    XCTAssertTrue(
      try PDFImport.extract(reopened, topic: topic, hash: "book", cards: [legacy, note]).isEmpty)
    XCTAssertEqual(
      try PDFImport.extract(reopened, topic: topic, hash: "other", cards: cards).count, 2)
    storedMark.contents = "A different annotation at the same position"
    markup.update(cards, in: reader)
    XCTAssertTrue(storedMark.shouldDisplay)
    XCTAssertEqual(
      try PDFImport.extract(reopened, topic: topic, hash: "book", cards: cards).map(\.notesText),
      [storedMark.contents!])
    XCTAssertEqual(try Data(contentsOf: url), original)
  }
}

extension StudyTests {
  func testReferenceDraftPreservesHierarchyAndUnrelatedLinks() throws {
    let db = try Database(inMemory: true)
    let topic = Topic(title: "Connections")
    let elsewhere = Topic(title: "Other")
    try db.insertTopic(topic)
    try db.insertTopic(elsewhere)
    let parent = NoteCard(topicId: topic.id, title: "Parent")
    let child = NoteCard(topicId: topic.id, title: "Child", groupNoteId: parent.id)
    let third = NoteCard(topicId: topic.id, title: "Third")
    let outside = NoteCard(topicId: elsewhere.id, title: "Outside")
    for card in [parent, child, third, outside] { try db.insertCard(card) }
    let incoming = CardLink(
      topicId: topic.id, sourceCardId: third.id, targetCardId: child.id, label: "Evidence")
    let untouched = CardLink(
      topicId: topic.id, sourceCardId: parent.id, targetCardId: third.id, label: "Context")
    try db.insertLink(incoming)
    try db.insertLink(untouched)
    var draft = LinkDraft(card: child, links: [incoming, untouched])
    XCTAssertEqual(draft.links, [incoming])
    draft.add(child)
    draft.add(outside)
    draft.add(third)
    draft.add(parent)
    XCTAssertEqual(draft.links.count, 2)
    XCTAssertEqual(try db.linksForTopic(id: topic.id).count, 2)
    draft.links[0].isBidirectional = true
    draft.links[0].label = "  Supports  "
    draft.links[1].label = ""
    XCTAssertNotNil(try db.transaction { try draft.apply(to: db) })
    let graph = try db.notebookGraph(id: topic.id)
    let edited = try XCTUnwrap(graph.links.first { $0.id == incoming.id })
    XCTAssertEqual(edited.label, "Supports")
    XCTAssertTrue(edited.isBidirectional)
    XCTAssertEqual(edited.neighbor(of: third.id), child.id)
    XCTAssertEqual(try db.getCard(id: child.id)?.groupNoteId, parent.id)
    XCTAssertTrue(graph.links.contains(untouched))
    var removal = LinkDraft(card: child, links: graph.links)
    removal.links.removeAll()
    XCTAssertNotNil(try db.transaction { try removal.apply(to: db) })
    XCTAssertEqual(try db.linksForTopic(id: topic.id), [untouched])
    XCTAssertNotNil(try db.getCard(id: third.id))
    XCTAssertEqual(try db.getCard(id: child.id)?.groupNoteId, parent.id)
    XCTAssertThrowsError(try db.transaction { try draft.apply(to: db) })
  }

  func testMissingReferenceRollsBackCardAndLinkChanges() throws {
    let db = try Database(inMemory: true)
    let topic = Topic(title: "Links")
    try db.insertTopic(topic)
    var owner = NoteCard(topicId: topic.id, title: "Original")
    let other = NoteCard(topicId: topic.id, title: "Keep")
    let missing = NoteCard(topicId: topic.id, title: "Missing")
    try db.insertCard(owner)
    try db.insertCard(other)
    let old = CardLink(
      topicId: topic.id, sourceCardId: owner.id, targetCardId: other.id, label: "Keep")
    try db.insertLink(old)
    var draft = LinkDraft(card: owner, links: [old])
    draft.links.removeAll()
    draft.add(missing)
    owner.title = "Unsaved"
    XCTAssertThrowsError(
      try db.transaction {
        try db.updateCard(owner)
        try draft.apply(to: db)
      })
    XCTAssertEqual(try db.getCard(id: owner.id)?.title, "Original")
    XCTAssertEqual(try db.linksForTopic(id: topic.id), [old])
  }
}

extension StudyTests {
  func testOpeningFitYieldsToPanAndZoom() {
    let pane = CGSize(width: 393, height: 726)
    let fit = MobileMapFit(nodes: [CGRect(x: 40, y: 40, width: 220, height: 108)],
                           viewport: pane, purpose: .opening)
    let geometry = MapScrollGeometry(content: pane, viewport: pane, scale: fit.scale)
    let origin = CGPoint(x: (pane.width / 2 - fit.center.x * fit.scale).rounded(),
                         y: (pane.height / 2 - fit.center.y * fit.scale).rounded())
    let visible = geometry.visible(origin: origin)
    XCTAssertTrue(fit.stillCentered(in: visible, zoom: fit.scale))
    XCTAssertFalse(fit.stillCentered(in: visible.offsetBy(dx: -20, dy: 0), zoom: fit.scale))
    XCTAssertFalse(fit.stillCentered(in: visible.offsetBy(dx: 0, dy: 20), zoom: fit.scale))
    XCTAssertFalse(fit.stillCentered(in: visible, zoom: fit.scale * 1.2))
  }

  func testMapFitMatchesMacAtDifferentPaneSizesAndCardCounts() {
    for count in [1, 2, 15, 16, 20] {
      let nodes = (0..<count).map { index -> CGRect in
        let x = 1200 + CGFloat(index % 4) * 300
        let y = 600 + CGFloat(index / 4) * 120
        return CGRect(x: x, y: y, width: 220, height: 64)
      }
      for width: CGFloat in [720, 1133, 1440] {
        let pane = CGSize(width: width, height: 650)
        var mac = CanvasViewport(viewportSize: pane)
        mac.zoomToFit(nodes: nodes)
        let fit = MobileMapFit(nodes: nodes, viewport: pane, purpose: .fit)
        XCTAssertEqual(fit.scale, mac.zoomScale)
        XCTAssertEqual(fit.center, mac.screenToCanvas(CGPoint(x: width / 2, y: 325)))
      }
    }
  }

  func testFitMapCanRevealDistantCardsWithoutChangingLayerNavigation() {
    let pane = CGSize(width: 320, height: 300)
    let nodes = [CGRect(x: 20, y: 40, width: 220, height: 40),
                 CGRect(x: 8000, y: 4600, width: 220, height: 40)]
    let layer = MobileMapFit(nodes: nodes, viewport: pane, purpose: .navigation)
    XCTAssertEqual(layer.scale, 0.6)
    let fit = MobileMapFit(nodes: nodes, viewport: pane, purpose: .fit)
    XCTAssertLessThan(fit.scale, 0.1)
    XCTAssertEqual(fit.center.x, layer.center.x, accuracy: 0.001)
    XCTAssertEqual(fit.center.y, layer.center.y, accuracy: 0.001)
    for node in nodes {
      let rect = CGRect(x: pane.width / 2 + (node.minX - fit.center.x) * fit.scale,
                        y: pane.height / 2 + (node.minY - fit.center.y) * fit.scale,
                        width: node.width * fit.scale, height: node.height * fit.scale)
      XCTAssertTrue(CGRect(origin: .zero, size: pane).contains(rect))
    }
  }

  func testOpeningMapUsesMacScaleUntilCardsReachTheControls() {
    let nodes = [CGRect(x: 40, y: 40, width: 220, height: 32),
                 CGRect(x: 40, y: 128, width: 220, height: 114)]
    for pane in [CGSize(width: 566, height: 660), CGSize(width: 367, height: 328),
                 CGSize(width: 330, height: 290), CGSize(width: 393, height: 720)] {
      for large in [true, false] {
        let metrics = MapControlMetrics(largeTargets: large)
        let corners = MapCornerLayout(viewport: pane, zoomWidth: metrics.zoomWidth, modeCount: 2, preference: nil)
        let fit = MobileMapFit(nodes: nodes, viewport: pane, purpose: .opening, corners: corners)
        if pane.height >= 600 {
          var mac = CanvasViewport(viewportSize: pane)
          mac.zoomToFit(nodes: nodes)
          XCTAssertEqual(fit.scale, mac.zoomScale)
          XCTAssertEqual(fit.center, mac.screenToCanvas(CGPoint(x: pane.width / 2, y: pane.height / 2)))
        }
        for card in nodes {
          let rect = CGRect(x: pane.width / 2 + (card.minX - fit.center.x) * fit.scale,
                            y: pane.height / 2 + (card.minY - fit.center.y) * fit.scale,
                            width: card.width * fit.scale, height: card.height * fit.scale)
          XCTAssertTrue(CGRect(origin: .zero, size: pane).contains(rect))
          for control in [corners.modeFrame, corners.zoomFrame, corners.overviewFrame].compactMap({ $0 }) {
            XCTAssertFalse(rect.intersects(control), "Opening \(rect) behind \(control) in \(pane)")
          }
        }
      }
    }
  }

  func testOpeningSparseMapKeepsReadableZoomAndLandsOnACard() {
    let pane = CGSize(width: 390, height: 328)
    let cards = [CGRect(x: 40, y: 40, width: 220, height: 32),
                 CGRect(x: 2440, y: 1240, width: 220, height: 32)]
    let opening = MobileMapFit(nodes: cards, viewport: pane, purpose: .opening)
    XCTAssertEqual(opening.scale, 0.6)
    XCTAssertEqual(opening.center, CGPoint(x: cards[0].midX, y: cards[0].midY))
    let fit = MobileMapFit(nodes: cards, viewport: pane, purpose: .fit)
    XCTAssertLessThan(fit.scale, opening.scale)
  }

  func testFitLeavesClearCornersAloneAndKeepsLayerNavigationAtReadingScale() {
    let pane = CGSize(width: 734, height: 328)
    let corners = MapCornerLayout(viewport: pane, zoomWidth: 177, modeCount: 2, preference: nil)
    let nodes = [CGRect(x: 40, y: 40, width: 220, height: 32),
                 CGRect(x: 1240, y: 1640, width: 220, height: 32),
                 CGRect(x: 2440, y: 40, width: 220, height: 32)]
    // The bounding box reaches the panel, but the card in that column is at the top.
    let regular = MobileMapFit(nodes: nodes, viewport: pane, purpose: .fit)
    let clear = MobileMapFit(nodes: nodes, viewport: pane, purpose: .fit, corners: corners)
    XCTAssertEqual(clear.scale, regular.scale)
    XCTAssertEqual(clear.center, regular.center)
    let layer = MobileMapFit(nodes: nodes, viewport: pane, purpose: .navigation, corners: corners)
    XCTAssertEqual(layer.scale, 0.6)
    XCTAssertEqual(layer.center.x, regular.center.x, accuracy: 0.001)
    XCTAssertEqual(layer.center.y, regular.center.y, accuracy: 0.001)
  }

  func testFoldedSelectionKeepsItsNearestVisibleParentInView() {
    let topic = UUID()
    let other = NoteCard(topicId: topic, title: "Review")
    let root = NoteCard(topicId: topic, title: "Observe")
    let parent = NoteCard(topicId: topic, title: "Practice", groupNoteId: root.id, isFolded: true)
    let child = NoteCard(topicId: topic, title: "Example", groupNoteId: parent.id)
    let cards = [other, root, parent, child]
    XCTAssertEqual(Branch.visibleFocus(child.id, in: cards, visible: [other.id, root.id, parent.id]), parent.id)
    XCTAssertEqual(Branch.visibleFocus(child.id, in: cards, visible: [other.id, root.id]), root.id)
    XCTAssertEqual(Branch.visibleFocus(child.id, in: cards, visible: Set(cards.map(\.id))), child.id)
    XCTAssertNil(Branch.visibleFocus(UUID(), in: cards, visible: [other.id]))
  }

  func testMapFitPansSingleRowAboveDividerAtMacScale() {
    let pane = CGSize(width: 367, height: 328)
    let corners = MapCornerLayout(viewport: pane, zoomWidth: 120.5, modeCount: 2, preference: nil)
    let row = [CGRect(x: 40, y: 40, width: 220, height: 62), CGRect(x: 340, y: 40, width: 220, height: 62)]
    let regular = MobileMapFit(nodes: row, viewport: pane, purpose: .fit)
    for x in [0, pane.width - NotebookDivider.reach] {
      let grip = CGRect(x: x, y: 162, width: NotebookDivider.reach, height: NotebookDivider.touchSize)
      let fit = MobileMapFit(nodes: row, viewport: pane, purpose: .fit, corners: corners, grip: grip)
      XCTAssertEqual(fit.scale, regular.scale)
      XCTAssertEqual(fit.center.x, regular.center.x, accuracy: 0.001)
      let bottom = pane.height / 2 + (row[0].maxY - fit.center.y) * fit.scale
      XCTAssertLessThanOrEqual(bottom, grip.minY - MapCornerLayout.gap + 0.001)
    }
  }

  func testMapFitClearsTheSplitHandleAfterAvoidingTheOverview() {
    let pane = CGSize(width: 367, height: 328)
    let corners = MapCornerLayout(viewport: pane, zoomWidth: 120.5, modeCount: 2, preference: true)
    let nodes = [CGRect(x: 40, y: 40, width: 220, height: 62),
                 CGRect(x: 40, y: 166, width: 220, height: 62),
                 CGRect(x: 340, y: 166, width: 220, height: 62)]
    func project(_ card: CGRect, _ fit: MobileMapFit) -> CGRect {
      CGRect(x: pane.width / 2 + (card.minX - fit.center.x) * fit.scale,
             y: pane.height / 2 + (card.minY - fit.center.y) * fit.scale,
             width: card.width * fit.scale, height: card.height * fit.scale)
    }
    let original = MobileMapFit(nodes: nodes, viewport: pane, purpose: .fit, corners: corners)
    let leading = CGRect(x: 0, y: 162, width: NotebookDivider.reach, height: NotebookDivider.touchSize)
    XCTAssertTrue(project(nodes[1], original).intersects(leading))
    for grip in [leading, leading.offsetBy(dx: pane.width - leading.width, dy: 0),
                 CGRect(x: 0, y: 162, width: 44, height: 44)] {
      let fit = MobileMapFit(nodes: nodes, viewport: pane, purpose: .fit, corners: corners, grip: grip)
      XCTAssertGreaterThan(fit.scale, 0.45)
      for card in nodes {
        let rect = project(card, fit)
        XCTAssertTrue(CGRect(origin: .zero, size: pane).contains(rect))
        for control in [grip, corners.modeFrame, corners.zoomFrame, corners.overviewFrame].compactMap({ $0 }) {
          XCTAssertFalse(rect.intersects(control), "\(rect) under \(control)")
        }
      }
    }
    // The top branch has no child. Empty paper to its right needs no clearance.
    let gap = CGRect(x: pane.width - 50, y: project(nodes[0], original).minY, width: 50, height: 44)
    let clear = MobileMapFit(nodes: nodes, viewport: pane, purpose: .fit, corners: corners, grip: gap)
    XCTAssertEqual(clear.scale, original.scale)
    XCTAssertEqual(clear.center, original.center)
  }

  func testLandscapeFitKeepsBranchDropEdgesClearOfTheLayerButton() throws {
    let pane = CGSize(width: 566, height: 626)
    let corners = MapCornerLayout(viewport: pane, zoomWidth: 120.5, modeCount: 2, preference: nil)
    let panel = try XCTUnwrap(corners.overviewFrame)
    let topic = UUID()
    let cards = ["Observe", "Practice", "Review"].enumerated().map { index, name in
      NoteCard(topicId: topic, title: name, notesText: "Stage \(index + 1)")
    }
    let nodes = Array(MobileMapLayout(cards, freeform: false).tree.frames.values)
    let bounds = nodes.reduce(CGRect.null) { $0.union($1) }
    let regular = MobileMapFit(nodes: nodes, viewport: pane, purpose: .fit)
    let fit = MobileMapFit(nodes: nodes, viewport: pane, purpose: .fit, corners: corners)
    XCTAssertEqual(fit.scale, regular.scale, "There is room beside the overview at the Mac scale")
    let projected = CGRect(x: pane.width / 2 + (bounds.minX - fit.center.x) * fit.scale,
                           y: pane.height / 2 + (bounds.minY - fit.center.y) * fit.scale,
                           width: bounds.width * fit.scale, height: bounds.height * fit.scale)
    XCTAssertGreaterThanOrEqual(projected.minY, 2 + 44 + MapCornerLayout.gap)
    XCTAssertLessThanOrEqual(projected.maxX, panel.minX - MapCornerLayout.gap + 0.001)
    XCTAssertGreaterThanOrEqual(projected.minX, MapControlMetrics.leading)
    XCTAssertLessThanOrEqual(projected.maxY, pane.height - MapCornerLayout.target)
  }

  func testFitMovesEdgeCardsClearOfTheOverviewAndItsButton() throws {
    let roomy = CGSize(width: 734, height: 562)
    let corners = MapCornerLayout(viewport: roomy, zoomWidth: 177, modeCount: 2, preference: nil)
    let overview = try XCTUnwrap(corners.overviewFrame)
    let pair = [CGRect(x: 40, y: 40, width: 220, height: 32),
                CGRect(x: 500, y: 408, width: 220, height: 32)]
    let centered = MobileMapFit(nodes: pair, viewport: roomy, purpose: .fit)
    let moved = MobileMapFit(nodes: pair, viewport: roomy, purpose: .fit, corners: corners)
    XCTAssertEqual(moved.scale, centered.scale)
    XCTAssertGreaterThan(moved.center.y, centered.center.y)
    let lowerEdge = roomy.height / 2 + (pair[1].maxY - moved.center.y) * moved.scale
    XCTAssertEqual(lowerEdge, overview.minY - MapCornerLayout.gap, accuracy: 0.001)

    for (width, height, span, expanded) in [(734, 328, 2400, true), (1133, 650, 2400, true),
                                           (390, 345, 2400, false), (744, 500, 15000, true)] {
      let pane = CGSize(width: width, height: height)
      let layout = MapCornerLayout(viewport: pane, zoomWidth: 177, modeCount: 2, preference: expanded)
      let panel = try XCTUnwrap(layout.overviewFrame)
      let nodes = [CGRect(x: 40, y: 40, width: 220, height: 32),
                   CGRect(x: span + 40, y: span * 2 / 3 + 40, width: 220, height: 32)]
      let regular = MobileMapFit(nodes: nodes, viewport: pane, purpose: .fit)
      let fit = MobileMapFit(nodes: nodes, viewport: pane, purpose: .fit, corners: layout)
      XCTAssertLessThanOrEqual(fit.scale, regular.scale)
      if width == 734 {
        // Height limits the scale here. Both columns fit without a horizontal pan.
        XCTAssertEqual(fit.center.x, regular.center.x, accuracy: 0.001)
        let projectedHeight = nodes[0].union(nodes[1]).height * fit.scale
        XCTAssertEqual(projectedHeight, layout.zoomFrame.minY - MapCornerLayout.gap - 52, accuracy: 0.001)
      }
      if width == 1133 { XCTAssertLessThan(fit.scale, regular.scale) }
      if span > 10000 { XCTAssertLessThan(fit.scale, 0.1) }
      for node in nodes {
        let projected = CGRect(x: pane.width / 2 + (node.minX - fit.center.x) * fit.scale,
                               y: pane.height / 2 + (node.minY - fit.center.y) * fit.scale,
                               width: node.width * fit.scale, height: node.height * fit.scale)
        XCTAssertTrue(CGRect(origin: .zero, size: pane).contains(projected))
        XCTAssertFalse(panel.insetBy(dx: -5, dy: -5).intersects(projected))
        if width == 734 {
          XCTAssertGreaterThanOrEqual(projected.minY, 52 - 0.001)
          XCTAssertLessThan(projected.maxY, pane.height - 44)
        }
      }
    }
  }

  func testMapControlsShareDesktopGeometryAndExpandForAccessibility() {
    let standard = MapControlMetrics(largeTargets: false)
    let large = MapControlMetrics(largeTargets: true)
    XCTAssertEqual(standard.zoomWidth, 120.5)
    XCTAssertEqual(large.zoomWidth, 176.5)
    XCTAssertEqual(MapControlMetrics.zoomHeight, 26)
    XCTAssertEqual(MapControlMetrics.modeDiameter + MapControlMetrics.modeSpacing, MapCornerLayout.target)
    XCTAssertEqual(MapCornerLayout.zoomInset + MapCornerLayout.target / 2, 33)
    XCTAssertEqual(MapCornerLayout.zoomInset + MapCornerLayout.modeLift + MapCornerLayout.target / 2, 38)
    for width in stride(from: CGFloat(320), through: 600, by: 0.5) {
      let pane = CGSize(width: width, height: 328)
      let normal = MapCornerLayout(viewport: pane, zoomWidth: standard.zoomWidth, modeCount: 2, preference: nil)
      XCTAssertTrue(normal.expanded)
      XCTAssertEqual(normal.lift, 0)
      XCTAssertEqual(normal.stackModes, width < 354.5)
    }
  }

  func testSelectedMapActionsLeaveRoomForZoomAndCompactOverview() throws {
    for pane in [CGSize(width: 367, height: 328), CGSize(width: 566, height: 642)] {
      let height: CGFloat = 170.5
      let alignment = MapCornerLayout.selectionAlignment(height: pane.height, cardHeight: height)
      let card = CGRect(x: (pane.width - 261) / 2, y: pane.height * alignment.y - height / 2,
                        width: 261, height: height)
      let actions = MapActionFrames(card: card, pane: pane, top: MapCornerLayout.toolbarTop,
                                    showToolbar: true, editing: false)
      let corner = MapCornerLayout(viewport: pane, zoomWidth: 120.5, modeCount: 2, preference: nil)
      let button = MapCornerLayout(viewport: pane, zoomWidth: 120.5, modeCount: 2, preference: false)
      XCTAssertFalse(actions.toolbar.intersects(card))
      XCTAssertGreaterThanOrEqual(actions.toolbar.minY, MapCornerLayout.toolbarTop)
      XCTAssertFalse(actions.covers(corner.zoomFrame))
      XCTAssertFalse(actions.covers(try XCTUnwrap(button.overviewFrame)))
      XCTAssertEqual(actions.covers(try XCTUnwrap(corner.overviewFrame)), pane.height < 400)
      if pane.height > 400 {
        XCTAssertEqual(alignment, .center)
        XCTAssertEqual(actions.toolbar.origin, MapCardToolbar.origin(card: card, pane: pane, top: MapCornerLayout.toolbarTop))
      }
    }
  }

  func testTallImageSharesTopRowWithLayerPickerOnlyInShortSplit() {
    for width: CGFloat in [320, 393, 430, 566] {
      for height: CGFloat in [328, 640] {
        let pane = CGSize(width: width, height: height)
        let card = CGRect(x: width / 2 - 110, y: height / 2 - 105, width: 220, height: 210)
        let actions = MapActionFrames(card: card, pane: pane, top: MapCornerLayout.toolbarTop,
                                      showToolbar: true, editing: false)
        let corners = MapCornerLayout(viewport: pane, zoomWidth: 120.5, modeCount: 2, preference: nil)
        XCTAssertFalse(actions.toolbar.intersects(card))
        XCTAssertFalse(actions.toolbar.intersects(corners.zoomFrame))
        XCTAssertFalse(actions.toolbar.intersects(corners.modeFrame))
        XCTAssertTrue(CGRect(origin: .zero, size: pane).contains(actions.toolbar))
        if height < 400 {
          XCTAssertEqual(actions.toolbar.minY, MapCornerLayout.layerInset)
          XCTAssertGreaterThanOrEqual(actions.toolbar.minX, MapCornerLayout.besideLayer)
        } else {
          XCTAssertEqual(actions.toolbar.origin, MapCardToolbar.origin(card: card, pane: pane, top: MapCornerLayout.toolbarTop))
        }
      }
    }
  }

  func testMapCornersPreserveTheCenterAndRestoreTheWideLayout() {
    func corners(_ width: CGFloat, _ height: CGFloat, modes: Int = 2, expanded: Bool? = nil) -> MapCornerLayout {
      MapCornerLayout(viewport: CGSize(width: width, height: height), zoomWidth: 176.5,
                      modeCount: modes, preference: expanded)
    }
    // Landscape phone, equal split. Both control groups share the bottom edge.
    let split = corners(366.5, 328)
    XCTAssertTrue(split.expanded)
    XCTAssertTrue(split.stackModes)
    XCTAssertEqual(split.lift, 0)
    XCTAssertFalse(corners(366.5, 328, modes: 0).stackModes)
    XCTAssertFalse(corners(566, 642).stackModes)
    XCTAssertFalse(corners(566, 642, expanded: false).expanded)

    let narrow = corners(320, 328)
    XCTAssertTrue(narrow.fits)
    XCTAssertFalse(narrow.expanded)
    XCTAssertEqual(narrow.lift, 0)
    XCTAssertTrue(corners(320, 328, expanded: true).expanded)
    XCTAssertGreaterThan(corners(320, 328, expanded: true).lift, 88)
    XCTAssertTrue(corners(320, 600).expanded)
    XCTAssertFalse(corners(320, 180, expanded: true).fits)
    for width in stride(from: CGFloat(320), through: 600, by: 0.5) {
      for height: CGFloat in [250, 300, 328, 440, 500, 700] {
        for count in 0...2 {
          let layout = corners(width, height, modes: count)
          guard layout.expanded else { continue }
          let top = height - layout.lift - 16 - 100
          XCTAssertGreaterThanOrEqual(top, height / 2 + 22)
          if layout.lift == 0 {
            let rowWidth = 176.5 + (layout.stackModes || count == 0 ? 0 : 46)
            XCTAssertLessThanOrEqual(16 + rowWidth + 6, width - 16 - 150)
          }
        }
      }
    }
  }

  func testOverviewScrollAnchorAndVisibleArea() {
    let viewport = CGSize(width: 390, height: 430)
    for scale: CGFloat in [0.25, 1, 2.4] {
      for content in [CGSize(width: 4000, height: 3200), CGSize(width: 100, height: 100)] {
        let map = MapScrollGeometry(content: content, viewport: viewport, scale: scale)
        for target in [CGPoint.zero, CGPoint(x: content.width / 2, y: content.height / 2),
                       CGPoint(x: content.width, y: content.height)] {
          let anchor = map.anchor(center: target)
          let origin = CGPoint(x: map.inset.width - anchor.x * (map.scrollSize.width - viewport.width),
                               y: map.inset.height - anchor.y * (map.scrollSize.height - viewport.height))
          let visible = map.visible(origin: origin)
          XCTAssertEqual(visible.midX, target.x, accuracy: 0.001)
          XCTAssertEqual(visible.midY, target.y, accuracy: 0.001)
          XCTAssertEqual(visible.width, viewport.width / scale, accuracy: 0.001)
          XCTAssertEqual(map.canvasPoint(map.scrollPoint(target)), target)
        }
      }
      let map = MapScrollGeometry(content: CGSize(width: 4000, height: 3200), viewport: viewport, scale: scale)
      let target = CGPoint(x: 2000, y: 1600)
      let touch = UnitPoint(x: 0.2, y: 0.7)
      let pinch = map.anchor(center: target, at: touch)
      XCTAssertEqual(pinch.x * (map.scrollSize.width - viewport.width) + touch.x * viewport.width,
                     map.scrollPoint(target).x, accuracy: 0.001)
      XCTAssertEqual(pinch.y * (map.scrollSize.height - viewport.height) + touch.y * viewport.height,
                     map.scrollPoint(target).y, accuracy: 0.001)
      XCTAssertEqual(map.anchor(center: CGPoint(x: -10, y: 5000)), UnitPoint(x: 0, y: 1))
    }
  }

  func testCardClipboardContent() {
    var card = NoteCard(topicId: UUID(), title: "Raw title")
    XCTAssertEqual(card.clipboardContent, "Raw title")
    card.notesText = "First line\nSecond line"
    XCTAssertEqual(card.clipboardContent, card.notesText)
    card.highlightText = "  Highlight  "
    XCTAssertEqual(card.clipboardContent, "  Highlight  ")
    card.title = ""
    XCTAssertEqual(card.clipboardContent, "  Highlight  ")
  }

  @MainActor func testMapCardProportions() throws {
    func size(_ card: NoteCard) throws -> CGSize {
      let view = MapCardLabel(card: card).frame(width: 220)
        .mapCardSurface(border: .black, selected: false)
      let image = try XCTUnwrap(ImageRenderer(content: view).uiImage)
      XCTAssertEqual(image.size.width, 220)
      XCTAssertLessThanOrEqual(image.size.height, TreeLayout.estimatedCardHeight(for: card) + 1)
      return image.size
    }
    var card = NoteCard(topicId: UUID(), title: "Observation")
    let header = try size(card)
    XCTAssertEqual(header.height, 32, accuracy: 2)
    card.highlightText = "One line"
    let excerpt = try size(card)
    XCTAssertEqual(excerpt.height - header.height, 30, accuracy: 2)
    card.notesText = "One comment"
    XCTAssertEqual(try size(card).height - excerpt.height, 20, accuracy: 2)
    card.title = ""
    XCTAssertLessThan(try size(card).height, excerpt.height + 12)
    card.highlightText = String(repeating: "A long excerpt with mixed text 中文 and spaces. ", count: 12)
    XCTAssertGreaterThan(try size(card).height, 160)
    card.emphasisList = ["A long excerpt with mixed text 中文 and spaces."]
    XCTAssertGreaterThan(try size(card).height, 160)
    card.highlightPicHash = "scan"
    let scanHeight = TreeLayout.estimatedCardHeight(for: card)
    card.highlightText = ""
    XCTAssertEqual(TreeLayout.estimatedCardHeight(for: card), scanHeight,
                   "Hidden OCR must not reserve extra rows below the image")
  }

  func testColorUndoKeepsOtherChangesAndRejectsStaleSwatches() throws {
    let db = try Database(inMemory: true)
    let topic = Topic(title: "Notebook")
    try db.insertTopic(topic)
    let card = NoteCard(topicId: topic.id, title: "Field", colorIndex: 2)
    try db.insertCard(card)
    let edit = MapColorEdit(id: card.id, topic: topic.id, before: 2, after: 4)
    var saved = try edit.apply(in: db, forward: true)
    var history = MapHistory()
    history.record(.color(edit))
    XCTAssertEqual(saved.colorIndex, 4)
    saved.notesText = "Another window"
    try db.updateCard(saved)
    XCTAssertEqual(try history.reverse(redoing: false, db: db), card.id)
    XCTAssertEqual(try db.getCard(id: card.id)?.colorIndex, 2)
    XCTAssertEqual(try db.getCard(id: card.id)?.notesText, saved.notesText)
    try db.setCardColor(id: card.id, colorIndex: 5)
    XCTAssertThrowsError(try history.reverse(redoing: true, db: db))
    XCTAssertEqual(history.label(redoing: true), "Redo Change Color")
    XCTAssertEqual(try db.getCard(id: card.id)?.colorIndex, 5)
    try db.deleteCard(id: card.id)
    XCTAssertThrowsError(try edit.apply(in: db, forward: true))
  }

  func testCardEditorHistoryRestoresOneSaveWithoutRevertingReviewProgress() throws {
    let db = try Database(inMemory: true)
    let topic = Topic(title: "Notes")
    try db.insertTopic(topic)
    let deck = try db.createDeck(title: "Reading")
    let parent = NoteCard(topicId: topic.id, title: "Source")
    let other = NoteCard(topicId: topic.id, title: "Other")
    let first = ExcerptSegment(text: "A", rects: [HighlightRect(page: 0, x: 2, y: 4, width: 30, height: 8)])
    let second = ExcerptSegment(text: "B", rects: [HighlightRect(page: 2, x: 2, y: 4, width: 30, height: 8)])
    var card = NoteCard(topicId: topic.id, title: "Question", notesText: "Old",
                        groupNoteId: parent.id, tags: ["a"], emphasisList: ["A"])
    card.setPassages([first, second])
    card.mapOrder = 8
    for value in [parent, other, card] { try db.insertCard(value) }
    let before = try XCTUnwrap(db.getCard(id: card.id))
    let original = CardLink(topicId: topic.id, sourceCardId: other.id, targetCardId: card.id, label: "Old")
    try db.insertLink(original)
    var links = LinkDraft(card: before, links: [original])
    links.links[0].label = "  Compare  "
    links.links[0].isBidirectional = true
    var draft = before
    draft.title = "Evidence helps answer this question"
    draft.colorIndex = 5
    draft.tags = ["b"]
    draft.notesText = "Formatted"
    draft.richComments = [RichNoteComment(text: draft.notesText, rtf: Data([1, 2]))]
    draft.groupNoteId = nil
    draft.mapOrder = nil
    draft.setPassages([second])
    let edit = try XCTUnwrap(db.transaction {
      try MapCardEdit.save(draft, replacing: before, layer: nil, links: links, deck: deck.id, in: db)
    })
    var history = MapHistory()
    history.record(.editor(edit))
    let memberships = try db.memberships(of: card.id)
    XCTAssertNotNil(memberships[deck.id])
    let schedule = try db.recordCardReview(id: card.id, quality: 5)
    let independent = CardLink(topicId: topic.id, sourceCardId: card.id, targetCardId: parent.id, label: "See")
    try db.insertLink(independent)
    try db.setCardFolded(id: card.id, folded: true)
    for _ in 0..<2 {
      XCTAssertEqual(try history.reverse(redoing: false, db: db), card.id)
      var restored = try XCTUnwrap(db.getCard(id: card.id))
      XCTAssertTrue(restored.isFolded)
      restored.isFolded = false
      restored.updatedAt = before.updatedAt
      XCTAssertEqual(restored, before)
      XCTAssertEqual(try Set(db.linksForTopic(id: topic.id)), [original, independent])
      XCTAssertTrue(try db.cardsForDeck(deckId: deck.id).isEmpty)
      XCTAssertEqual(try db.reviewItem(cardId: card.id)?.repetitions, schedule.repetitions)
      XCTAssertEqual(try history.reverse(redoing: true, db: db), card.id)
      let result = try XCTUnwrap(db.getCard(id: card.id))
      XCTAssertEqual(result.richComments, draft.richComments)
      XCTAssertEqual(result.excerptSegments, [second])
      XCTAssertEqual(result.highlightRects, second.rects)
      XCTAssertNil(result.groupNoteId)
      XCTAssertNil(result.mapOrder)
      XCTAssertTrue(result.isFolded)
      XCTAssertEqual(try db.memberships(of: card.id), memberships)
      XCTAssertEqual(try db.reviewItem(cardId: card.id)?.repetitions, schedule.repetitions)
      XCTAssertEqual(try db.linksForTopic(id: topic.id).first { $0.id == original.id }?.label, "Compare")
    }
    // A changed reference must roll back the card, membership and history together.
    try db.deleteLink(id: original.id)
    XCTAssertThrowsError(try history.reverse(redoing: false, db: db))
    XCTAssertEqual(history.label(redoing: false), "Undo Edit Card")
    XCTAssertEqual(try db.getCard(id: card.id)?.title, "Evidence helps answer this question")
    XCTAssertEqual(try db.memberships(of: card.id), memberships)
  }

  func testWindowDraftsMergeIndependentEditsAndRejectConflictingSaves() throws {
    let db = try Database(inMemory: true)
    let topic = Topic(title: "Two readers")
    try db.insertTopic(topic)
    let card = NoteCard(topicId: topic.id, title: "Before", notesText: "Original")
    try db.insertCard(card)
    let opening = try XCTUnwrap(db.getCard(id: card.id))
    func save(_ draft: NoteCard) throws -> MapCardEdit? {
      try db.transaction(immediate: true) {
        try MapCardEdit.save(draft, replacing: opening, layer: nil, links: LinkDraft(card: opening, links: []),
                             deck: nil, in: db)
      }
    }
    var first = opening
    first.title = "We learn from new evidence"
    let rename = try XCTUnwrap(save(first))
    var second = opening
    second.notesText = "New notes"
    let annotate = try XCTUnwrap(save(second))
    XCTAssertEqual(annotate.after.title, first.title)
    XCTAssertEqual(annotate.after.notesText, second.notesText)
    XCTAssertThrowsError(try MapCardEdit.checkUnchanged(opening, stored: db.getCard(id: card.id)))
    second.title = "This title conflicts with another"
    XCTAssertThrowsError(try save(second))
    XCTAssertEqual(try db.getCard(id: card.id), annotate.after)
    try rename.apply(in: db, forward: false)
    XCTAssertEqual(try db.getCard(id: card.id)?.notesText, second.notesText)
    try annotate.apply(in: db, forward: false)
    XCTAssertEqual(try db.getCard(id: card.id)?.title, opening.title)
    try annotate.apply(in: db, forward: true)
    try rename.apply(in: db, forward: true)
    XCTAssertEqual(try db.getCard(id: card.id)?.notesText, second.notesText)
    try db.deleteCard(id: card.id)
    XCTAssertThrowsError(try save(first))
    XCTAssertNil(try db.getCard(id: card.id))
  }

  func testEditorHistoryKeepsHiddenParentAndRejectsStaleEdits() throws {
    let db = try Database(inMemory: true)
    let topic = Topic(title: "Imported")
    try db.insertTopic(topic)
    let root = NoteCard(topicId: topic.id, title: "Book")
    let card = NoteCard(topicId: topic.id, title: "Child", groupNoteId: root.id)
    try db.insertCard(root)
    try db.insertCard(card)
    var shown = try XCTUnwrap(db.getCard(id: card.id))
    shown.groupNoteId = nil
    var draft = shown
    draft.title = "Evidence changes the original conclusion"
    let links = LinkDraft(card: draft, links: [])
    let edit = try XCTUnwrap(db.transaction {
      try MapCardEdit.save(draft, replacing: shown, layer: nil, links: links, deck: nil, in: db)
    })
    XCTAssertEqual(edit.after.groupNoteId, root.id)
    XCTAssertThrowsError(try db.transaction {
      try MapCardEdit.save(shown, replacing: shown, layer: nil, links: links, deck: nil, in: db)
    })
    var later = edit.after
    later.notesText = "Other window"
    try db.updateCard(later)
    try edit.apply(in: db, forward: false)
    XCTAssertEqual(try db.getCard(id: card.id)?.groupNoteId, root.id)
    XCTAssertEqual(try db.getCard(id: card.id)?.notesText, later.notesText)
    later.title = "Another reader changed this card"
    try db.updateCard(later)
    XCTAssertThrowsError(try edit.apply(in: db, forward: true))
    XCTAssertEqual(try db.getCard(id: card.id)?.title, later.title)
  }

  func testCardEditorCreationAndNoOpSaveKeepDeckAndLayerHistory() throws {
    let db = try Database(inMemory: true)
    let topic = Topic(title: "Notebook")
    try db.insertTopic(topic)
    let deck = try db.createDeck(title: "Deck")
    let target = NoteCard(topicId: topic.id, title: "Reference")
    let anchor = NoteCard(topicId: topic.id, title: "Child Map 1", mindLinks: [target.id])
    try db.insertCard(anchor)
    try db.insertCard(target)
    let card = NoteCard(topicId: topic.id, title: "Here is a new observation")
    var links = LinkDraft(card: card, links: [])
    links.add(target)
    let saved = try XCTUnwrap(db.transaction {
      try MapCardEdit.save(card, replacing: nil, layer: anchor.id, links: links, deck: deck.id, in: db)
    })
    let review = try XCTUnwrap(db.reviewItem(cardId: card.id))
    XCTAssertNil(try db.transaction {
      try MapCardEdit.save(saved.after, replacing: saved.after, layer: nil,
        links: LinkDraft(card: card, links: links.links), deck: deck.id, in: db)
    })
    try saved.apply(in: db, forward: false)
    XCTAssertNil(try db.getCard(id: card.id))
    XCTAssertNil(try db.reviewItem(cardId: card.id))
    XCTAssertEqual(try db.getCard(id: anchor.id)?.mindLinks, [target.id])
    XCTAssertTrue(try db.linksForTopic(id: topic.id).isEmpty)
    try saved.apply(in: db, forward: true)
    XCTAssertEqual(try db.getCard(id: anchor.id)?.mindLinks, [target.id, card.id])
    XCTAssertEqual(try db.reviewItem(cardId: card.id), review)
    XCTAssertEqual(try db.linksForTopic(id: topic.id), links.links)
    XCTAssertEqual(try db.cardsForDeck(deckId: deck.id).map(\.id), [card.id])
  }

  func testEditedTitlesRejectShortDraftsButUndoCanRestoreLegacyValues() throws {
    let db = try Database(inMemory: true)
    let topic = Topic(title: "Legacy")
    try db.insertTopic(topic)
    let card = NoteCard(topicId: topic.id, title: "Old", highlightText: "Excerpt")
    try db.insertCard(card)
    let invalid = MapTitleEdit(id: card.id, topic: topic.id, original: card.title, replacement: "Short")
    XCTAssertThrowsError(try invalid.apply(in: db, forward: true))
    var draft = card
    draft.title = "Short"
    XCTAssertThrowsError(try db.transaction {
      try MapCardEdit.save(draft, replacing: card, layer: nil, links: LinkDraft(card: card, links: []), deck: nil, in: db)
    })
    let clear = MapTitleEdit(id: card.id, topic: topic.id, original: card.title, replacement: "")
    XCTAssertThrowsError(try clear.apply(in: db, forward: true))
    let rename = MapTitleEdit(id: card.id, topic: topic.id, original: card.title,
                              replacement: "A named excerpt needs an abstract")
    try rename.apply(in: db, forward: true)
    XCTAssertEqual(try db.getCard(id: card.id)?.title, rename.replacement)
    try rename.apply(in: db, forward: false)
    XCTAssertEqual(try db.getCard(id: card.id)?.title, "Old")
  }

  func testInlineTitleUndoPreservesCommentAndDetectsConflicts() throws {
    let db = try Database(inMemory: true)
    let topic = Topic(title: "Field notes")
    try db.insertTopic(topic)
    var card = NoteCard(topicId: topic.id, highlightText: "Original excerpt")
    try db.insertCard(card)
    let edit = MapTitleEdit(id: card.id, topic: topic.id, original: "", replacement: "Two\nlines describe this idea")
    try edit.apply(in: db, forward: true)
    var history = MapHistory()
    history.record(edit)
    card = try XCTUnwrap(db.getCard(id: card.id))
    XCTAssertEqual(card.title, "Two\nlines describe this idea")
    card.notesText = "New comment"
    try db.updateCard(card)
    _ = try history.reverse(redoing: false, db: db)
    XCTAssertEqual(try db.getCard(id: card.id)?.title, "")
    XCTAssertEqual(try db.getCard(id: card.id)?.notesText, "New comment")
    _ = try history.reverse(redoing: true, db: db)
    card.title = "Another editor changed this title"
    try db.updateCard(card)
    XCTAssertThrowsError(try history.reverse(redoing: false, db: db))
    XCTAssertEqual(try db.getCard(id: card.id)?.title, "Another editor changed this title")
  }

  func testLargeMapSiblingActionsUseOnlyAdjacentPeers() throws {
    let topic = UUID()
    let roots = (0..<600).map { NoteCard(topicId: topic, startPage: $0) }
    let child = NoteCard(topicId: topic, groupNoteId: roots[0].id)
    let neighbors = BranchNeighbors.index(Array(roots.reversed()) + [child])
    XCTAssertEqual(neighbors.count, 601)
    XCTAssertNil(neighbors[child.id]?.previous)
    XCTAssertNil(neighbors[child.id]?.next)
    for (i, card) in roots.enumerated() {
      let pair = try XCTUnwrap(neighbors[card.id])
      XCTAssertEqual(pair.previous, i == 0 ? nil : roots[i - 1].id)
      XCTAssertEqual(pair.next, i + 1 == roots.count ? nil : roots[i + 1].id)
    }
  }

  func testOutlineBranchMoves() throws {
    let db = try Database(inMemory: true)
    let topic = Topic(title: "Field notes")
    try db.insertTopic(topic)
    let root = NoteCard(topicId: topic.id, title: "Folded", mindPos: .zero, isFolded: true)
    let child = NoteCard(topicId: topic.id, title: "Match", groupNoteId: root.id)
    let other = NoteCard(topicId: topic.id, title: "Sibling", mindPos: CGPoint(x: 4, y: 90))
    let anchor = NoteCard(topicId: topic.id, title: "Child Map Notes", mindLinks: [root.id, other.id])
    let outside = NoteCard(topicId: topic.id, title: "Outside")
    for card in [root, child, other, anchor, outside] { try db.insertCard(card) }
    func snapshot() throws -> [NoteCard] { try db.cardsForTopic(id: topic.id) }
    let original = try snapshot()
    var history = MapHistory()
    let move = try XCTUnwrap(db.moveOutlineBranch(child.id, .outdent, layer: anchor.id, snapshot: original))
    history.record(move)
    XCTAssertNil(try db.getCard(id: child.id)?.groupNoteId)
    XCTAssertEqual(try db.getCard(id: root.id)?.isFolded, true)
    XCTAssertEqual(try db.getCard(id: anchor.id)?.mindLinks, [root.id, other.id, child.id])
    XCTAssertNil(try db.getCard(id: outside.id)?.mapOrder)
    XCTAssertThrowsError(try db.moveOutlineBranch(other.id, .before(root.id), layer: anchor.id, snapshot: original))
    XCTAssertEqual(try history.reverse(redoing: false, db: db), child.id)
    XCTAssertEqual(try db.getCard(id: child.id)?.groupNoteId, root.id)
    XCTAssertEqual(try db.getCard(id: anchor.id)?.mindLinks, anchor.mindLinks)
    XCTAssertEqual(try history.reverse(redoing: true, db: db), child.id)
    let reorder = try XCTUnwrap(db.moveOutlineBranch(root.id, .end, layer: anchor.id, snapshot: snapshot()))
    XCTAssertEqual(try db.getCard(id: other.id)?.mindPos, other.mindPos)
    XCTAssertEqual(try db.getCard(id: root.id)?.mapOrder, 2)
    try db.applyMapMove(reorder.reversed)
    XCTAssertNil(try db.moveOutlineBranch(other.id, .indent(outside.id), layer: anchor.id, snapshot: snapshot()))
  }

  func testBranchInsertionAndUndoInsideChildMap() throws {
    let db = try Database(inMemory: true)
    let topic = Topic(title: "Field notes")
    try db.insertTopic(topic)
    var parent = NoteCard(topicId: topic.id, bookMD5: "field", title: "Parent", mindPos: .zero,
                          isFolded: true, startPage: 4, colorIndex: 3)
    parent.mapOrder = 2
    try db.insertCard(parent)
    let anchor = NoteCard(topicId: topic.id, title: "Child Map Field", mindLinks: [parent.id])
    try db.insertCard(anchor)
    var history = MapHistory()
    let child = try MapNoteCreation.branch(from: parent.id, topic: topic.id, child: true, layer: anchor.id, db: db)
    XCTAssertEqual(child.card.groupNoteId, parent.id)
    XCTAssertEqual(child.card.bookMD5, "field")
    XCTAssertEqual(child.card.startPage, 4)
    XCTAssertEqual(child.card.colorIndex, 3)
    XCTAssertEqual(child.card.mindPos, CGPoint(x: 260, y: 0))
    XCTAssertEqual(try db.getCard(id: parent.id)?.isFolded, false)
    XCTAssertEqual(try db.getCard(id: anchor.id)?.mindLinks, [parent.id])
    history.record(child)
    XCTAssertEqual(try history.reverse(redoing: false, db: db), child.card.id)
    XCTAssertEqual(try history.reverse(redoing: true, db: db), child.card.id)
    let sibling = try MapNoteCreation.branch(from: parent.id, topic: topic.id, child: false, layer: anchor.id, db: db)
    XCTAssertNil(sibling.card.groupNoteId)
    XCTAssertEqual(sibling.card.mapOrder, parent.mapOrder)
    XCTAssertEqual(try db.getCard(id: anchor.id)?.mindLinks, [parent.id, sibling.card.id])
  }

  func testFreeNoteUndoPreservesLayerAndLaterEdits() throws {
    let db = try Database(inMemory: true)
    let topic = Topic(title: "Field notes")
    try db.insertTopic(topic)
    let root = NoteCard(topicId: topic.id, title: "First")
    try db.insertCard(root)
    let anchor = NoteCard(topicId: topic.id, title: "Child Map Field", mindLinks: [root.id])
    try db.insertCard(anchor)
    let note = NoteCard(topicId: topic.id, title: "An observation from the field", mindPos: CGPoint(x: -23, y: 810))
    var history = MapHistory()
    history.record(try MapNoteCreation(card: note, layer: anchor.id).insert(in: db))
    XCTAssertEqual(try db.getCard(id: anchor.id)?.mindLinks, [root.id, note.id])
    XCTAssertEqual(try history.reverse(redoing: false, db: db), note.id)
    XCTAssertNil(try db.getCard(id: note.id))
    XCTAssertEqual(try db.getCard(id: anchor.id)?.mindLinks, [root.id])
    XCTAssertEqual(try history.reverse(redoing: true, db: db), note.id)
    var edited = try XCTUnwrap(db.getCard(id: note.id))
    XCTAssertEqual(edited.mindPos, note.mindPos)
    XCTAssertNil(edited.bookMD5)
    XCTAssertEqual(try db.getCard(id: anchor.id)?.mindLinks, [root.id, note.id])
    let child = NoteCard(topicId: topic.id, title: "Later child", groupNoteId: note.id)
    try db.insertCard(child)
    XCTAssertThrowsError(try history.reverse(redoing: false, db: db))
    try db.deleteCard(id: child.id)
    edited.notesText = "Later comment"
    try db.updateCard(edited)
    XCTAssertThrowsError(try history.reverse(redoing: false, db: db))
    XCTAssertEqual(try db.getCard(id: note.id)?.notesText, "Later comment")
    XCTAssertEqual(try db.getCard(id: anchor.id)?.mindLinks, [root.id, note.id])

    let invalid = NoteCard(topicId: topic.id, title: "Missing map", mindPos: .zero)
    XCTAssertThrowsError(try MapNoteCreation(card: invalid, layer: UUID()).insert(in: db))
    XCTAssertNil(try db.getCard(id: invalid.id))
  }

  func testSearchPreviewAccountsForTheZoomedMatchWhileTyping() {
    let search = MapSearch()
    search.presented = true
    search.choose(UUID())
    search.matchHeight = 142
    search.canvasHeight = 241
    XCTAssertFalse(search.previewOnly)
    XCTAssertTrue(search.hidesLayer)
    let anchor = MapCornerLayout.searchAlignment(height: search.canvasHeight, cardHeight: search.matchHeight)
    let top = search.canvasHeight * anchor.y - search.matchHeight / 2
    XCTAssertGreaterThanOrEqual(top, MapCornerLayout.compactStart - 0.01)
    XCTAssertLessThanOrEqual(top + search.matchHeight, search.canvasHeight - 12)
    search.typing = true
    XCTAssertTrue(search.previewOnly)
    search.canvasHeight = MapCornerLayout.searchHeight(for: 142)
    XCTAssertFalse(search.previewOnly)
    XCTAssertFalse(search.compactMatch)
    XCTAssertFalse(search.hidesLayer)
    search.matchHeight += 1
    XCTAssertTrue(search.previewOnly)
    search.choose(nil)
    XCTAssertFalse(search.previewOnly)
    search.close()
    XCTAssertFalse(search.typing)
  }

  func testPDFSearchPreviewUsesTheShortCanvasOnlyWhileFocused() {
    let position = MapScrollPosition()
    let search = MapSearch()
    position.findingPDFText = true
    XCTAssertFalse(position.previewsSearch(search))
    search.canvasHeight = 100
    XCTAssertTrue(position.previewsSearch(search))
    XCTAssertTrue(position.hidesCardControls(in: search))
    XCTAssertFalse(search.presented)
    search.canvasHeight = 500
    XCTAssertFalse(position.hidesCardControls(in: search))
    search.canvasHeight = 100
    position.findingPDFText = false
    XCTAssertFalse(position.previewsSearch(search))
    XCTAssertFalse(position.hidesCardControls(in: search))
  }

  func testInlineTitleClearsLayerPickerAboveLandscapeKeyboard() {
    let card = CGRect(x: 60, y: 72, width: 220, height: 84)
    let search = MapSearch()
    let position = MapScrollPosition()
    position.titleCard = NoteCard(topicId: UUID())
    // A landscape Mini leaves 190 pt above the software keyboard. At
    // 150% the 126 pt card would normally start 32 pt below the pane top.
    for height: CGFloat in [86, MapCornerLayout.searchHeight - 1, MapCornerLayout.searchHeight, 190, 264, 620] {
      search.canvasHeight = height
      let layer = !position.hidesCardControls(in: search)
      for scale: CGFloat in [0.85, 1, 1.5, 2, 3] {
        let geometry = MapScrollGeometry(content: CGSize(width: 600, height: 800),
          viewport: CGSize(width: 566, height: height), scale: scale)
        let focus = geometry.inlineTitleFocus(in: card, reservingLayer: layer)
        let anchor = geometry.anchor(center: focus)
        let offset = anchor.y * (geometry.scrollSize.height - height)
        let top = geometry.scrollPoint(card.origin).y - offset
        XCTAssertEqual(focus.x, card.midX)
        XCTAssertGreaterThanOrEqual(top, layer ? MapCornerLayout.layerInset + MapCornerLayout.target : 0)
        XCTAssertLessThanOrEqual(top + 28 * scale, height)
        if height >= card.height * scale + (layer ? 2 * MapCornerLayout.toolbarTop : 0) {
          XCTAssertEqual(focus.y, card.midY)
        }
        if height == 190 && scale == 1.5 {
          XCTAssertTrue(layer)
          XCTAssertEqual(top, MapCornerLayout.toolbarTop, accuracy: 0.01)
          XCTAssertLessThanOrEqual(top + card.height * scale, height)
        }
      }
    }
  }

  func testInlineTitleControlsFollowTheAvailablePane() {
    let position = MapScrollPosition()
    let search = MapSearch()
    let draft = NoteCard(topicId: UUID(), title: "Child")
    position.titleCard = draft
    position.editorHeight = 150
    XCTAssertFalse(position.hidesCardControls(in: search))
    search.canvasHeight = 100
    XCTAssertTrue(position.hidesCardControls(in: search))
    XCTAssertEqual(position.titleCard?.id, draft.id)
    search.canvasHeight = 500
    XCTAssertFalse(position.hidesCardControls(in: search))
    XCTAssertEqual(position.editorHeight, 150)
    position.titleCard = NoteCard(topicId: draft.topicId, title: "Sibling")
    XCTAssertEqual(position.editorHeight, 0)
    position.titleCard = nil
    search.canvasHeight = 100
    XCTAssertFalse(position.hidesCardControls(in: search))
    search.presented = true
    XCTAssertTrue(position.hidesCardControls(in: search))
  }

  func testZoomedOutMapKeepsBoundedExtraContent() {
    let visible = CGRect(x: 2400, y: 1200, width: 1800, height: 2400)
    let region = MapScrollGeometry.renderRegion(around: visible)
    XCTAssertTrue(region.contains(visible))
    XCTAssertEqual(region.width, 2240)
    XCTAssertEqual(region.height, 3040)
    XCTAssertTrue(region.contains(visible.offsetBy(dx: 200, dy: 300)))
  }

  func testProjectedCardActionsFollowTheSurfaceInsideThePane() {
    let pane = CGSize(width: 375, height: 450)
    func dock(_ x: CGFloat, _ y: CGFloat) -> CGRect {
      MapActionFrames(card: CGRect(x: x, y: y, width: 187, height: 120),
                      pane: pane, top: 48, showToolbar: true, editing: false, projectedDock: true).dock(in: pane)
    }
    XCTAssertEqual(dock(90, 52).minY, 172)
    XCTAssertEqual(dock(90, 120).minY, 240)
    XCTAssertEqual(dock(90, 170).minY, 290)
    for x in [-100, 40, 340] {
      XCTAssertTrue(CGRect(origin: .zero, size: pane).contains(dock(CGFloat(x), 300)))
    }
    XCTAssertTrue(dock(400, 50).isNull)
    for zoom: CGFloat in [0.1, 0.35, 0.87, 1.04, 1.5, 2] {
      let width = TreeLayoutConfiguration().nodeSize.width * zoom
      let card = CGRect(x: (pane.width - width) / 2 + 10, y: 76, width: width, height: 80)
      for direct in [true, false] {
        let row = MapActionFrames(card: card, pane: pane, top: 48, showToolbar: direct,
                                  editing: false, projectedDock: true).dock(in: pane)
        XCTAssertEqual(row.width, min(pane.width, width), accuracy: 0.01)
        XCTAssertEqual(row.height, row.width * 27 / 220, accuracy: 0.01)
        XCTAssertEqual(row.minY, card.maxY)
        if width <= pane.width {
          XCTAssertEqual(row.minX, card.minX, accuracy: 0.01)
          XCTAssertEqual(row.maxX, card.maxX, accuracy: 0.01)
        }
      }
    }
    for pane in [CGSize(width: 320, height: 245), CGSize(width: 375, height: 330), CGSize(width: 560, height: 665)] {
      let modes = MapCornerLayout(viewport: pane, zoomWidth: 121, modeCount: 2, preference: nil).modeFrame
      let tall = CGRect(x: 36, y: -325, width: 230, height: 1500)
      let actions = MapActionFrames(card: tall, pane: pane, top: 48, showToolbar: false,
                                    editing: false, projectedDock: true).dock(in: pane, avoiding: modes)
      XCTAssertFalse(actions.intersects(modes))
      XCTAssertEqual(actions.minX, tall.minX)
      XCTAssertEqual(actions.width, tall.width)
      XCTAssertTrue(CGRect(origin: .zero, size: pane).contains(actions))
      XCTAssertLessThan(actions.maxY, pane.height - MapCornerLayout.zoomInset - MapCornerLayout.target)
    }
  }

  func testMapActionRowReservesSpaceAroundSelectedCard() throws {
    let topic = UUID()
    let first = NoteCard(topicId: topic, title: "First", mindPos: .zero)
    let second = NoteCard(topicId: topic, title: "Second", mindPos: CGPoint(x: 0, y: 82))
    let extraHeight = MapCardDock.height
    XCTAssertEqual(extraHeight, 27)
    XCTAssertEqual(MapCardDock.width, 220)
    for freeform in [false, true] {
      let normal = MobileMapLayout([first, second], freeform: freeform)
      let selected = MobileMapLayout([first, second], freeform: freeform, extraHeights: [first.id: extraHeight])
      let original = try XCTUnwrap(normal.tree.frames[first.id])
      let expanded = try XCTUnwrap(selected.tree.frames[first.id])
      XCTAssertEqual(expanded.height, original.height + extraHeight)
      XCTAssertFalse(expanded.intersects(try XCTUnwrap(selected.tree.frames[second.id])))
    }
  }

  @MainActor func testMapDragRejectsForeignProviderWithoutConsumingOwnMove() async {
    let topic = UUID()
    let a = NoteCard(topicId: topic, title: "A")
    let b = NoteCard(topicId: topic, title: "B")
    let cards = [a, b]
    let frames = TreeLayout.layout(cards: cards).frames
    let drag = MapDrag(), other = MapDrag()
    let mine = drag.begin(a.id, cards: cards, frames: frames)
    let foreign = other.begin(a.id, cards: cards, frames: frames)
    let committed = expectation(description: "Only the originating window's card moved")
    let drop = MapDrop.child(b.id)
    _ = drag.finish(foreign, drop: drop) { _, _ in XCTFail("Accepted a drag from another window") }
    XCTAssertTrue(drag.finish(mine, drop: drop) { id, result in
      XCTAssertEqual(id, a.id)
      XCTAssertEqual(result, drop)
      committed.fulfill()
    })
    await fulfillment(of: [committed], timeout: 2)
    XCTAssertFalse(drag.finish(mine, drop: drop) { _, _ in XCTFail("Replayed a drop") })
  }

  @MainActor func testMapDragSupersededBeforeProviderReturns() async {
    let topic = UUID()
    let a = NoteCard(topicId: topic, title: "A")
    let b = NoteCard(topicId: topic, title: "B")
    let cards = [a, b]
    let frames = TreeLayout.layout(cards: cards).frames
    let drag = MapDrag()
    let first = drag.begin(a.id, cards: cards, frames: frames)
    let stale = expectation(description: "Superseded drop")
    stale.isInverted = true
    let current = expectation(description: "Current drop")
    XCTAssertTrue(drag.finish(first, drop: .child(b.id)) { _, _ in stale.fulfill() })
    // Both lifts occur on the main actor before it can deliver either result.
    let second = drag.begin(b.id, cards: cards, frames: frames)
    XCTAssertTrue(drag.finish(second, drop: .beside(a.id, after: false)) { id, result in
      XCTAssertEqual(id, b.id)
      XCTAssertEqual(result, .beside(a.id, after: false))
      current.fulfill()
    })
    await fulfillment(of: [current], timeout: 2)
    await fulfillment(of: [stale], timeout: 0.15)
  }

  @MainActor func testMapDragCancellationAndDuplicateDelivery() async throws {
    let topic = UUID()
    let a = NoteCard(topicId: topic, title: "A")
    let b = NoteCard(topicId: topic, title: "B")
    let cards = [a, b]
    let frames = TreeLayout.layout(cards: cards).frames
    let target = try XCTUnwrap(frames[b.id])
    let point = CGPoint(x: target.midX, y: target.midY)
    let drag = MapDrag()
    let old = drag.begin(a.id, cards: cards, frames: frames)
    drag.marker = drag.destination(point, frames: frames, scale: 1)
    XCTAssertEqual(drag.marker, .child(b.id))
    let cancelled = expectation(description: "Cancelled drop")
    cancelled.isInverted = true
    XCTAssertTrue(drag.finish(old, drop: .child(b.id)) { _, _ in cancelled.fulfill() })
    drag.cancel()
    XCTAssertNil(drag.marker)
    XCTAssertNil(drag.destination(point, frames: frames, scale: 1))
    XCTAssertFalse(drag.finish(old, drop: .child(b.id)) { _, _ in cancelled.fulfill() })
    await fulfillment(of: [cancelled], timeout: 0.15)

    let valid = drag.begin(a.id, cards: cards, frames: frames)
    let moved = expectation(description: "Only one drop enters history")
    moved.assertForOverFulfill = true
    for _ in 0..<2 {
      _ = drag.finish(valid, drop: .child(b.id)) { _, _ in moved.fulfill() }
    }
    await fulfillment(of: [moved], timeout: 2)
    XCTAssertNil(drag.destination(point, frames: frames, scale: 1))
  }

  func testFreeformHistoryOrdersTitleMoveAndResetAndProtectsLaterMoves() throws {
    let db = try Database(inMemory: true)
    let topic = Topic(title: "Freeform history")
    try db.insertTopic(topic)
    let card = NoteCard(topicId: topic.id, title: "Initial")
    try db.insertCard(card)
    var history = MapHistory()
    let title = MapTitleEdit(id: card.id, topic: topic.id, original: "Initial", replacement: "An edited title for history")
    try title.apply(in: db, forward: true)
    history.record(title)
    let point = CGPoint(x: 95, y: 135)
    history.record(.position(try XCTUnwrap(db.setMapPosition(point, for: card))))
    let moved = try XCTUnwrap(db.getCard(id: card.id))
    history.record(.position(try XCTUnwrap(db.setMapPosition(nil, for: moved))))
    XCTAssertTrue(history.changesPosition(redoing: false))
    XCTAssertEqual(try history.reverse(redoing: false, db: db), card.id)
    XCTAssertEqual(try db.getCard(id: card.id)?.mindPos, point)
    XCTAssertEqual(try history.reverse(redoing: false, db: db), card.id)
    XCTAssertNil(try db.getCard(id: card.id)?.mindPos)
    XCTAssertEqual(try db.getCard(id: card.id)?.title, "An edited title for history")
    XCTAssertFalse(history.changesPosition(redoing: false))
    XCTAssertTrue(history.changesPosition(redoing: true))
    XCTAssertEqual(try history.reverse(redoing: true, db: db), card.id)
    let other = CGPoint(x: 5, y: 9)
    let external = try XCTUnwrap(db.setMapPosition(other, for: moved))
    let revision = history.revision
    XCTAssertThrowsError(try history.reverse(redoing: false, db: db))
    XCTAssertThrowsError(try history.reverse(redoing: true, db: db))
    XCTAssertEqual(history.revision, revision)
    XCTAssertEqual(try db.getCard(id: card.id)?.mindPos, other)
    try db.applyMapMove(external.reversed)
    history.record(.position(try XCTUnwrap(db.setMapPosition(.zero, for: moved))))
    XCTAssertNil(history.label(redoing: true))
    XCTAssertEqual(try history.reverse(redoing: false, db: db), card.id)
    XCTAssertEqual(try db.getCard(id: card.id)?.mindPos, point)
  }

  func testFreeformPositionsAndReset() throws {
    let db = try Database(inMemory: true)
    let topic = Topic(title: "Map")
    try db.insertTopic(topic)
    var parent = NoteCard(topicId: topic.id, title: "Parent")
    var child = NoteCard(topicId: topic.id, title: "Child", groupNoteId: parent.id)
    let point = CGPoint(x: -60, y: -100)
    parent.mindPos = point
    child.mindPos = point
    try db.insertCard(parent)
    try db.insertCard(child)
    let map = MobileMapLayout([parent, child], freeform: true)
    let a = try XCTUnwrap(map.tree.frames[parent.id])
    let b = try XCTUnwrap(map.tree.frames[child.id])
    XCTAssertEqual(a.origin, CGPoint(x: 20, y: 20))
    XCTAssertFalse(a.intersects(b))
    XCTAssertNotNil(map.tree.connectorPath(parentID: parent.id, childID: child.id))
    XCTAssertEqual(
      MobileMapLayout([parent, child], freeform: false).tree.frames,
      TreeLayout.layout(cards: [parent, child]).frames)
    let moved = map.destination(from: a.origin, drag: CGSize(width: 160, height: 80), scale: 0.5)
    XCTAssertEqual(moved, CGPoint(x: 260, y: 60))
    var edited = child
    edited.title = "We learn from new evidence"
    try db.updateCard(edited)
    try db.setMapPosition(moved, for: child)
    XCTAssertThrowsError(try db.setMapPosition(nil, for: child))
    let saved = try XCTUnwrap(db.getCard(id: child.id))
    XCTAssertEqual(saved.mindPos, moved)
    XCTAssertEqual(saved.title, edited.title)
    XCTAssertEqual(saved.groupNoteId, parent.id)
    XCTAssertEqual(try db.getCard(id: parent.id)?.mindPos, point)
    try db.setMapPosition(nil, for: saved)
    XCTAssertNil(try db.getCard(id: child.id)?.mindPos)
  }
}

extension StudyTests {
  @MainActor func testReplaceRestoreRedoAndTransferPDF() async throws {
    let db = try Database(inMemory: true)
    let input = try samplePDF()
    let book = try await library.importSource(input, db: db)
    let original = try Data(contentsOf: library.source(book))
    let topic = try XCTUnwrap(db.allTopics().first)
    let card = NoteCard(topicId: topic.id, bookMD5: book.md5, title: "Keep", startPage: 1)
    try db.insertCard(card)
    try db.setBookmark(md5: book.md5, pageIndex: 1, isBookmarked: true)
    try db.updateDocumentPosition(md5: book.md5, pageIndex: 1, pageOffsetY: 0)
    let file = try annotatedSample(input, in: library.root)
    let revised = try Data(contentsOf: file)
    let pending = try PendingPDF(book: book, library: library, action: .replace, url: file)
    XCTAssertEqual(try db.getDocument(id: book.id)?.filePath, book.filePath)
    try FileManager.default.removeItem(at: file)
    let updated = try pending.apply(db: db)
    XCTAssertThrowsError(try pending.apply(db: db))
    XCTAssertEqual(updated.id, book.id)
    XCTAssertEqual(updated.md5, book.md5)
    let native = try library.exportPackage(.document(book.id), db: db)
    let imported = Library(id: UUID())
    defer {
      try? FileManager.default.removeItem(at: native.url.deletingLastPathComponent())
      try? FileManager.default.removeItem(at: imported.root)
    }
    let (nativeDB, missingNative) = try await imported.importMarginNote(native.url)
    XCTAssertEqual(missingNative, 0)
    let active = try XCTUnwrap(nativeDB.allDocuments().first)
    XCTAssertEqual(try Data(contentsOf: imported.source(active)), revised)
    XCTAssertEqual(try nativeDB.getCard(id: card.id)?.bookMD5, active.md5)
    XCTAssertEqual(updated.lastPageIndex, 1)
    XCTAssertEqual(try Data(contentsOf: library.source(updated)), revised)
    XCTAssertEqual(try Data(contentsOf: library.source(book)), original)
    XCTAssertEqual(try db.getBookmarks(for: book.md5), [1])
    XCTAssertEqual(try db.getCard(id: card.id)?.startPage, 1)
    XCTAssertEqual(try db.documentsForTopic(id: topic.id).first?.filePath, updated.filePath)
    let (folder, missing) = try library.exportFolder(db: db, into: library.root)
    XCTAssertEqual(missing, 0)
    XCTAssertEqual(
      try Data(contentsOf: folder.appending(path: "Sources/" + book.originalPDFName)), revised)
    let other = Library(id: UUID())
    defer { try? FileManager.default.removeItem(at: other.root) }
    let (copy, unavailable) = try other.importFolder(folder)
    XCTAssertEqual(unavailable, 0)
    let old = try XCTUnwrap(other.versions(updated, db: copy).previous)
    let restored = try PendingPDF(
      book: updated, library: other, action: .restore,
      url: other.root.appending(path: old)
    ).apply(db: copy)
    XCTAssertEqual(try Data(contentsOf: other.source(restored)), original)
    let next = try XCTUnwrap(other.versions(restored, db: copy).next)
    let redo = try PendingPDF(
      book: restored, library: other, action: .redo, url: other.root.appending(path: next))
    let again = try redo.apply(db: copy)
    XCTAssertEqual(try Data(contentsOf: other.source(again)), revised)
    let back = try PendingPDF(
      book: again, library: other, action: .restore, url: other.root.appending(path: old)
    ).apply(db: copy)
    _ = try PendingPDF(book: back, library: other, action: .replace, url: input).apply(db: copy)
    XCTAssertNil(try other.versions(back, db: copy).next)
    XCTAssertThrowsError(try redo.apply(db: copy))
  }

  @MainActor func testRenderedEPUBKeepsInkHistoryWithoutPDFReplacement() async throws {
    let db = try Database(inMemory: true)
    let input = try sampleEPUB(in: library.root)
    let book = try await library.importSource(input, db: db)
    XCTAssertFalse(book.supportsPDFReplacement)
    let original = library.source(book)
    XCTAssertThrowsError(try PendingPDF(book: book, library: library, action: .replace, url: original))
    let stroke = InkStroke(points: [CGPoint(x: 80, y: 100), CGPoint(x: 180, y: 200)],
                           width: 3, color: .blue, marker: false)
    let drawn = try InkEdit.save([.add(0, stroke)], book: book, library: library, db: db)
    let restored = try PendingPDF(book: drawn, library: library, action: .restore, url: original).apply(db: db)
    XCTAssertEqual(restored.filePath, book.filePath)
    let redone = try PendingPDF(book: restored, library: library, action: .redo, url: library.source(drawn)).apply(db: db)
    XCTAssertEqual(redone.filePath, drawn.filePath)
    XCTAssertEqual(try Data(contentsOf: library.ebookSource(redone)), try Data(contentsOf: input))
  }

  @MainActor func testRejectIncompatiblePDFVersions() async throws {
    let db = try Database(inMemory: true)
    let input = try samplePDF()
    let book = try await library.importSource(input, db: db)
    XCTAssertTrue(book.supportsPDFReplacement)
    let pdf = try XCTUnwrap(PDFDocument(url: input))
    let file = library.root.appending(path: "wrong.pdf")
    let page = try XCTUnwrap(pdf.page(at: 1))
    page.rotation = 90
    XCTAssertTrue(pdf.write(to: file))
    XCTAssertThrowsError(try PendingPDF(book: book, library: library, action: .replace, url: file))
    page.rotation = 0
    page.setBounds(CGRect(x: 0, y: 0, width: 300, height: 400), for: .cropBox)
    XCTAssertTrue(pdf.write(to: file))
    XCTAssertThrowsError(try PendingPDF(book: book, library: library, action: .replace, url: file))
    pdf.removePage(at: 1)
    XCTAssertTrue(pdf.write(to: file))
    XCTAssertThrowsError(try PendingPDF(book: book, library: library, action: .replace, url: file))
    XCTAssertFalse(book.ownsPDF("../" + book.originalPDFName))
    XCTAssertFalse(book.ownsPDF(UUID().uuidString + ".pdf"))
    XCTAssertEqual(try db.getDocument(id: book.id)?.filePath, book.filePath)
    XCTAssertTrue(try library.otherVersions(book, db: db).isEmpty)
  }
}

extension StudyTests {
  @MainActor func testShorteningMultilineEmphasisRemovesAllItsMarks() throws {
    let pdf = try XCTUnwrap(PDFDocument(url: samplePDF()))
    let page = try XCTUnwrap(pdf.page(at: 0))
    let whole = try XCTUnwrap(page.selection(for: page.bounds(for: .mediaBox)))
    let title = try XCTUnwrap(pdf.findString("Field notes", withOptions: []).first)
    let word = try XCTUnwrap(pdf.findString("Field", withOptions: []).first)
    let phrase = try XCTUnwrap(whole.string)
    let lines = PDFHighlightResolver.lineRects(from: whole, document: pdf)
    let wordLines = PDFHighlightResolver.lineRects(from: word, document: pdf)
    XCTAssertGreaterThan(lines.count, 1)
    let card = NoteCard(topicId: UUID(), highlightText: phrase, highlightRects: lines,
                        emphasisList: [phrase, "Field"], emphasisRects: lines + wordLines)
    let passage = try XCTUnwrap(HighlightPassage.passages(for: card, in: pdf).first)
    let updated = try XCTUnwrap(passage.edit(selection: title, in: pdf)).after
    XCTAssertEqual(updated.emphasisList, ["Field"])
    XCTAssertEqual(updated.emphasisRects, wordLines)
  }

  func testSavedPDFHighlightDeletesOnlySelectedPassage() throws {
    let db = try Database(inMemory: true)
    let topic = Topic(title: "Notes")
    try db.insertTopic(topic)
    let first = ExcerptSegment(text: "First shared phrase", rects: [HighlightRect(page: 0, x: 2, y: 4, width: 30, height: 8)])
    let second = ExcerptSegment(text: "Second shared phrase", rects: [HighlightRect(page: 1, x: 2, y: 4, width: 40, height: 8)])
    let card = NoteCard(topicId: topic.id, highlightText: "Custom excerpt", notesText: "My notes",
                        startPage: 0, endPage: 1, highlightRects: first.rects + second.rects,
                        emphasisList: ["First", "Second", "shared"], emphasisRects: first.rects + second.rects,
                        excerptSegments: [first, second])
    try db.insertCard(card)
    let target = SavedPDFHighlight(card: card, segment: second.id, lines: second.rects)
    XCTAssertEqual(target.text, second.text)
    let edit = try XCTUnwrap(target.removal())
    try edit.apply(in: db, forward: true)
    let stored = try XCTUnwrap(db.getCard(id: card.id))
    XCTAssertEqual(stored.highlightText, "Custom excerpt")
    XCTAssertEqual(stored.notesText, "My notes")
    XCTAssertEqual(stored.excerptSegments, [first])
    XCTAssertEqual(stored.emphasisList, ["First", "shared"])
    XCTAssertEqual(stored.emphasisRects, first.rects)
    XCTAssertEqual(stored.highlightRects, first.rects)
    XCTAssertNil(SavedPDFHighlight(card: stored, segment: nil, lines: first.rects).removal())
    var history = MapHistory()
    history.record(edit)
    XCTAssertEqual(try history.reverse(redoing: false, db: db), card.id)
    XCTAssertEqual(try db.getCard(id: card.id)?.excerptSegments, [first, second])
    XCTAssertEqual(try db.getCard(id: card.id)?.emphasisList, card.emphasisList)
  }

  @MainActor func testPassageToolbarTracksTheVisibleKnobAndStaysInPane() throws {
    let bounds = CGRect(x: 0, y: 0, width: 600, height: 240)
    let first = CGRect(x: 75, y: 30, width: 380, height: 15)
    let last = CGRect(x: 60, y: 55, width: 340, height: 20)
    let start = CGPoint(x: first.minX, y: first.minY - 5)
    let end = CGPoint(x: last.maxX, y: last.maxY + 8)
    let size = CGSize(width: 260, height: 44)
    let below = try XCTUnwrap(PDFSelectionBar.placement(in: bounds, first: first, last: last,
                                                        size: size, startKnob: start, endKnob: end))
    XCTAssertEqual(below.anchor, end.x)
    XCTAssertEqual(below.frame.midX, end.x)
    XCTAssertGreaterThanOrEqual(below.frame.minY, end.y + 22)
    let above = try XCTUnwrap(PDFSelectionBar.placement(in: bounds, first: first.offsetBy(dx: 0, dy: 150),
      last: last.offsetBy(dx: 0, dy: 150), size: size, startKnob: CGPoint(x: start.x, y: start.y + 150),
      endKnob: CGPoint(x: end.x, y: end.y + 150)))
    XCTAssertEqual(above.anchor, start.x)
    XCTAssertEqual(above.frame.minX, 10)
    XCTAssertLessThanOrEqual(above.frame.maxY, start.y + 150 - 22)
    for width in [CGFloat(220), 320, 375, 430, 560, 800] {
      let pane = CGRect(x: 23, y: 8, width: width, height: 260)
      for x in [pane.minX, pane.midX, pane.maxX] {
        let result = try XCTUnwrap(PDFSelectionBar.placement(in: pane, first: first, last: last,
          size: size, endKnob: CGPoint(x: x, y: end.y)))
        XCTAssertTrue(pane.contains(result.frame))
        XCTAssertGreaterThanOrEqual(result.anchor - result.frame.minX, 21)
        XCTAssertGreaterThanOrEqual(result.frame.maxX - result.anchor, 21)
      }
    }
  }

  @MainActor func testPassageToolbarClearsDividerAndRestoreTargets() throws {
    let bounds = CGRect(x: 0, y: 0, width: 366, height: 240)
    let line = CGRect(x: 4, y: 8, width: 320, height: 18)
    let row = CGSize(width: 350, height: 44)
    let original = try XCTUnwrap(PDFSelectionBar.placement(in: bounds, first: line, last: line, size: row))
    for leading in [false, true] {
      let split = PaneSplit(size: CGSize(width: 733, height: 372), across: true, fraction: 0.5, reversed: leading)
      for restore in [false, true] {
        let grip = try XCTUnwrap(split.pdfGrip(height: 372, both: !restore, restore: restore))
        let target = grip.frame(in: bounds)
        XCTAssertEqual(target.midY, 96)
        XCTAssertEqual(target.width, restore ? 44 : 50)
        XCTAssertEqual(leading ? target.minX : target.maxX, leading ? bounds.minX : bounds.maxX)
        XCTAssertTrue(original.frame.intersects(target))
        let placed = try XCTUnwrap(PDFSelectionBar.placement(in: bounds, first: line, last: line,
                                                            size: row, avoiding: target))
        XCTAssertEqual(placed.frame.width, row.width)
        XCTAssertGreaterThan(placed.frame.minY, target.maxY)
        XCTAssertEqual(placed.edge, placed.frame.minY)
        let match = CGRect(x: 24, y: 0, width: 150, height: 22)
        let tight = try XCTUnwrap(PDFSelectionBar.placement(in: bounds, first: match, last: match,
          size: row, avoiding: target, isFindMatch: true))
        XCTAssertLessThan(tight.frame.maxY, target.minY)
        XCTAssertGreaterThanOrEqual(tight.frame.minY, match.maxY + PDFPassageStyle.arrowHeight)
        let narrow = try XCTUnwrap(PDFSelectionBar.placement(in: bounds, first: line, last: line,
          size: CGSize(width: 200, height: 44), avoiding: target))
        XCTAssertEqual(narrow.frame.minY, original.frame.minY)
        XCTAssertFalse(narrow.frame.intersects(target))
      }
    }
  }

  @MainActor func testPassageToolbarAvoidsGripInShortAndStackedPanes() throws {
    let pane = CGRect(x: 0, y: 0, width: 320, height: 88)
    let line = CGRect(x: 0, y: 2, width: 200, height: 12)
    let size = CGSize(width: 350, height: 44)
    let grip = PDFPaneGrip.side(height: 220, leading: true, restore: false).frame(in: pane)
    let short = try XCTUnwrap(PDFSelectionBar.placement(in: pane, first: line, last: line,
      size: size, endKnob: CGPoint(x: 20, y: 17), avoiding: grip))
    XCTAssertGreaterThanOrEqual(short.frame.minY, 39)
    XCTAssertTrue(pane.contains(short.frame))
    XCTAssertFalse(short.frame.intersects(grip))
    XCTAssertLessThan(short.frame.width, pane.width - 8)
    let split = PaneSplit(size: CGSize(width: 320, height: 520), across: false, fraction: 0.5, reversed: false)
    let bottom = try XCTUnwrap(split.pdfGrip(height: 520, both: true, restore: false)).frame(in: pane)
    let docked = try XCTUnwrap(PDFSelectionBar.placement(in: pane, first: line, last: pane, size: size,
      avoiding: bottom))
    XCTAssertNil(docked.edge)
    XCTAssertTrue(pane.contains(docked.frame))
    XCTAssertLessThan(docked.frame.maxY, bottom.minY)
    XCTAssertEqual(docked.frame.width, 312)
    XCTAssertNil(split.pdfGrip(height: 520, both: false, restore: false))
  }

  @MainActor func testPassageToolbarTouchSizing() {
    func measure(large: Bool) -> CGSize {
      let view = UIHostingConfiguration {
        PDFSelectionCommands(hasTarget: false, canEmphasize: false, largeTargets: large) { _ in }
      }.margins(.all, 0).makeContentView()
      return view.systemLayoutSizeFitting(UIView.layoutFittingCompressedSize)
    }
    let normal = measure(large: false)
    let accessible = measure(large: true)
    XCTAssertEqual(PDFPassageStyle.pillHeight, 40)
    XCTAssertEqual(normal.height, 44)
    XCTAssertLessThanOrEqual(normal.width, 430)
    XCTAssertGreaterThanOrEqual(accessible.height, 44)
    XCTAssertGreaterThanOrEqual(accessible.width, 13 * 44)
  }

  @MainActor func testPassageGroupsFitNarrowPanesWithoutShrinkingActions() {
    for large in [false, true] {
      for hasTarget in [false, true] {
        let arrangement: PDFSelectionCommands.Arrangement = hasTarget ? .stacked : .paired
        let view = UIHostingConfiguration {
          PDFSelectionCommands(hasTarget: hasTarget, canEmphasize: hasTarget,
                               arrangement: arrangement, largeTargets: large) { _ in }
        }.margins(.all, 0).makeContentView()
        let size = view.systemLayoutSizeFitting(UIView.layoutFittingCompressedSize)
        let padding = 2 * PDFPassageStyle.horizontalPadding - PDFPassageStyle.itemSpacing
        XCTAssertLessThanOrEqual(size.width + padding, 320 - 8)
        XCTAssertEqual(size.height, hasTarget ? (large ? 220 : 132) : (large ? 132 : 88))
      }
    }
  }

  @MainActor func testPassageToolbarReflowsAsTheSameSelectionResizes() throws {
    let view = NotebookPDFView()
    let host = ReaderPDFHost(view)
    host.frame = CGRect(x: 0, y: 0, width: 600, height: 660)
    let pdf = try XCTUnwrap(PDFDocument(url: samplePDF()))
    view.document = pdf
    host.layoutIfNeeded()
    let selection = try XCTUnwrap(pdf.findString("Field notes", withOptions: []).first)
    let bar = host.selectionBar
    bar.configure(hasSelectedCard: false, covers: nil, perform: { _ in })
    bar.setDragSelection(selection)
    let strip = try XCTUnwrap(bar.subviews.compactMap { $0 as? UIScrollView }.first)
    for (width, height): (CGFloat, CGFloat) in [(600, 44), (420, 44), (320, 88), (420, 44), (600, 44)] {
      host.frame.size.width = width
      host.layoutIfNeeded()
      bar.layoutIfNeeded()
      XCTAssertFalse(strip.isHidden)
      XCTAssertEqual(strip.frame.height, height)
      XCTAssertEqual(strip.contentSize.width, strip.bounds.width)
      XCTAssertTrue(bar.bounds.contains(strip.frame))
      XCTAssertFalse(strip.frame.intersects(view.convert(selection.bounds(for: selection.pages[0]), from: selection.pages[0])))
      XCTAssertEqual(view.currentSelection?.string, "Field notes")
      XCTAssertNil(bar.hitTest(.zero, with: nil))
    }
  }

  @MainActor func testPDFNoteMenuPlacementAndActions() {
    for size in [CGSize(width: 320, height: 142), CGSize(width: 390, height: 725), CGSize(width: 566, height: 630)] {
      let bounds = CGRect(origin: .zero, size: size)
      let grips: [PDFPaneGrip?] = [nil, .bottom, .side(height: size.height + 88, leading: true, restore: true),
                                   .side(height: size.height + 88, leading: false, restore: false)]
      for grip in grips {
        for x in [bounds.minX, bounds.midX, bounds.maxX] {
          for y in [bounds.minY, bounds.midY, bounds.maxY] {
            let frame = PDFNoteMenu.frame(in: bounds, grip: grip, anchor: CGPoint(x: x, y: y), height: 221)
            XCTAssertTrue(bounds.contains(frame))
            let pane = bounds.offsetBy(dx: 372, dy: 88)
            let shifted = PDFNoteMenu.frame(in: pane, grip: grip,
                                            anchor: CGPoint(x: x + pane.minX, y: y + pane.minY), height: 221)
            XCTAssertEqual(shifted, frame.offsetBy(dx: pane.minX, dy: pane.minY))
            XCTAssertFalse(frame.intersects(grip?.frame(in: bounds) ?? .null))
            XCTAssertGreaterThanOrEqual(frame.height, 44)
            XCTAssertGreaterThanOrEqual(frame.width, 220)
          }
        }
      }
    }
    var card = NoteCard(topicId: UUID(), highlightText: "First")
    let single: [PDFNoteAction] = [.copyContent, .copyTitle, .edit, .deleteNote]
    XCTAssertEqual(PDFNoteAction.actions(for: card, segment: card.id), single)
    let second = ExcerptSegment(id: UUID(), text: "Second", rects: [])
    card.setPassages(card.effectiveSegments + [second])
    XCTAssertEqual(PDFNoteAction.actions(for: card, segment: UUID()), single)
    XCTAssertEqual(PDFNoteAction.actions(for: card, segment: second.id),
                   [.copyContent, .copyTitle, .edit, .deleteSegment, .deleteNote])
  }

  @MainActor func testPDFSelectionToolbarPlacement() throws {
    let bounds = CGRect(x: 0, y: 0, width: 320, height: 240)
    func place(_ first: CGRect, _ last: CGRect, width: CGFloat = 720) throws -> (frame: CGRect, edge: CGFloat?, anchor: CGFloat) {
      let placement = try XCTUnwrap(PDFSelectionBar.placement(in: bounds, first: first, last: last,
                                                               size: CGSize(width: width, height: 44)))
      XCTAssertTrue(bounds.contains(placement.frame))
      return placement
    }
    let top = CGRect(x: -5, y: 12, width: 35, height: 15)
    let bottom = CGRect(x: 280, y: 210, width: 44, height: 18)
    let below = try place(top, top, width: 180)
    XCTAssertEqual(below.edge, below.frame.minY)
    XCTAssertGreaterThan(below.frame.minY, top.maxY)
    let above = try place(bottom, bottom, width: 200)
    XCTAssertEqual(above.edge, above.frame.maxY)
    XCTAssertLessThan(above.frame.maxY, bottom.minY)
    let docked = try place(top, bottom)
    XCTAssertNil(docked.edge)
    XCTAssertEqual(docked.frame.width, 312)
    let middle = CGRect(x: 290, y: 100, width: 24, height: 18)
    for line in [middle, top] {
      let mark = try XCTUnwrap(PDFSelectionBar.placement(in: bounds, first: line, last: line,
                                                         size: CGSize(width: 120, height: 44), underline: true))
      XCTAssertTrue(bounds.contains(mark.frame))
      if line == middle { XCTAssertLessThan(mark.frame.maxY, line.minY) }
      else { XCTAssertGreaterThan(mark.frame.minY, line.maxY) }
    }
  }

  @MainActor func testClampedTextPointAtBottomMarginAndSuppressionRecovery() throws {
    let view = NotebookPDFView()
    let host = ReaderPDFHost(view)
    host.frame = CGRect(x: 0, y: 0, width: 600, height: 700)
    let pdf = try XCTUnwrap(PDFDocument(url: samplePDF()))
    view.document = pdf
    host.layoutIfNeeded()

    let page = try XCTUnwrap(pdf.page(at: 0))
    let lines = view.readableLineBounds(on: page)
    XCTAssertFalse(lines.isEmpty)
    let lastLine = try XCTUnwrap(lines.min(by: { $0.minY < $1.minY }))

    // Dragging deep into the bottom blank area snaps slightly past maxX to capture trailing punctuation.
    let clamped = view.clampedTextPoint(on: page, at: CGPoint(x: lastLine.minX + 10, y: max(0, lastLine.minY - 80)))
    XCTAssertEqual(clamped.y, lastLine.midY, accuracy: 0.5)
    XCTAssertEqual(clamped.x, lastLine.maxX + 1.0, accuracy: 0.5)

    // Selection still resolves to non-empty text ending at the last line when clamped.
    let firstLine = try XCTUnwrap(lines.max(by: { $0.maxY < $1.maxY }))
    let sel = try XCTUnwrap(pdf.selection(from: page, at: CGPoint(x: firstLine.minX + 2, y: firstLine.midY),
                                          to: page, at: clamped))
    XCTAssertFalse((sel.string ?? "").trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)

    // Suppression from a prior long-press lookup clears cleanly on a subsequent drag selection.
    let bar = host.selectionBar
    bar.configure(hasSelectedCard: false, covers: nil, perform: { _ in })
    bar.suppressCurrentTouch()
    XCTAssertTrue(bar.isSuppressedForTesting)
    XCTAssertFalse(bar.isVisible)

    bar.setDragSelection(sel)
    XCTAssertFalse(bar.isSuppressedForTesting)
    XCTAssertTrue(bar.isVisible)

    // Dragging into the next page's blank top margin (above its first readable text line)
    // stays anchored on page 0 rather than prematurely jumping onto page 1.
    if pdf.pageCount >= 2, let secondPage = pdf.page(at: 1) {
      let secondLines = view.readableLineBounds(on: secondPage)
      if let topSecondLine = secondLines.max(by: { $0.maxY < $1.maxY }) {
        let topSecondInView = view.convert(topSecondLine, from: secondPage)
        let pointInTopBlankMargin = CGPoint(x: topSecondInView.midX, y: topSecondInView.minY - 6)
        XCTAssertTrue(view.selectionTargetPage(for: pointInTopBlankMargin, startingOn: page) === page)
        let pointOnSecondText = CGPoint(x: topSecondInView.midX, y: topSecondInView.midY)
        XCTAssertTrue(view.selectionTargetPage(for: pointOnSecondText, startingOn: page) === secondPage)
      }
    }
  }

  func testPDFSelectionEditUndoPreservesOtherFields() throws {
    let db = try Database(inMemory: true)
    let topic = Topic(title: "Field notes")
    try db.insertTopic(topic)
    let card = NoteCard(topicId: topic.id, title: "Before", notesText: "First")
    try db.insertCard(card)
    let book = Document(title: "Field notes", filePath: "local.pdf", md5: "local", totalPages: 1)
    let selection = NoteCard(topicId: topic.id, bookMD5: book.md5, highlightText: "Evidence", startPage: 0,
                             highlightRects: [HighlightRect(page: 0, x: 1, y: 2, width: 20, height: 10)])
    var history = MapHistory()
    for use in [SelectionUse.passage, .notes, .title] {
      let old = try XCTUnwrap(db.getCard(id: card.id))
      let edit = PDFSelectionEdit(use: use, before: old, after: try use.draft(old, selection: selection, books: [book]))
      try edit.apply(in: db, forward: true)
      history.record(edit)
    }
    var saved = try XCTUnwrap(db.getCard(id: card.id))
    XCTAssertEqual(saved.bookMD5, book.md5)
    XCTAssertEqual(saved.title, "Evidence")
    XCTAssertEqual(saved.notesText, "First\n\nEvidence")
    saved.tags = ["other edit"]
    try db.updateCard(saved)
    for _ in 0..<3 { _ = try history.reverse(redoing: false, db: db) }
    let undone = try XCTUnwrap(db.getCard(id: card.id))
    XCTAssertEqual(undone.tags, saved.tags)
    XCTAssertEqual(undone.title, card.title)
    XCTAssertEqual(undone.notesText, card.notesText)
    XCTAssertEqual(undone.bookMD5, card.bookMD5)
    for _ in 0..<3 { _ = try history.reverse(redoing: true, db: db) }
    XCTAssertEqual(try db.getCard(id: card.id)?.highlightRects, selection.highlightRects)
    _ = try history.reverse(redoing: false, db: db)
    var reformatted = try XCTUnwrap(db.getCard(id: card.id))
    reformatted.richComments = [RichNoteComment(text: "Evidence", rtf: Data("styled".utf8))]
    try db.updateCard(reformatted)
    XCTAssertThrowsError(try history.reverse(redoing: false, db: db))
    XCTAssertEqual(try db.getCard(id: card.id)?.notesText, saved.notesText)
  }

  @MainActor func testResizeOnePassagePreservesCustomTextAndUndo() async throws {
    let db = try Database(inMemory: true)
    let book = try await library.importSource(samplePDF(), db: db)
    let topic = try XCTUnwrap(db.allTopics().first)
    let pdf = try XCTUnwrap(PDFDocument(url: library.source(book)))
    func selection(_ text: String) throws -> PDFSelection {
      try XCTUnwrap(pdf.findString(text, withOptions: []).first)
    }
    let a = ExcerptSegment(text: "Field notes", rects: PDFHighlightResolver.lineRects(from: try selection("Field notes"), document: pdf))
    let b = ExcerptSegment(text: "Active recall", rects: PDFHighlightResolver.lineRects(from: try selection("Active recall"), document: pdf))
    var card = NoteCard(topicId: topic.id, bookMD5: book.md5, title: "A card",
                        highlightText: "Custom wording", startPage: 0, endPage: 1,
                        highlightRects: a.rects + b.rects, emphasisList: ["Field", "recall"],
                        emphasisRects: PDFHighlightResolver.lineRects(from: try selection("Field"), document: pdf)
                        + PDFHighlightResolver.lineRects(from: try selection("recall"), document: pdf), excerptSegments: [a, b])
    try db.insertCard(card)
    let part = try XCTUnwrap(HighlightPassage.passages(for: card, in: pdf).last)
    let edit = try XCTUnwrap(part.edit(selection: try selection("Active"), in: pdf))
    try edit.apply(in: db, forward: true)
    var stored = try XCTUnwrap(db.getCard(id: card.id))
    XCTAssertEqual(stored.excerptSegments.map(\.id), [a.id, b.id])
    XCTAssertEqual(stored.excerptSegments[0], a)
    XCTAssertEqual(stored.excerptSegments[1].text, "Active")
    XCTAssertEqual(stored.highlightText, "Custom wording")
    XCTAssertEqual(stored.emphasisList, ["Field"])
    XCTAssertEqual(stored.emphasisRects.count, 1)
    stored.notesText = "Later comment"
    try db.updateCard(stored)
    var history = MapHistory()
    history.record(edit)
    XCTAssertEqual(try history.reverse(redoing: false, db: db), card.id)
    let undone = try XCTUnwrap(db.getCard(id: card.id))
    XCTAssertEqual(undone.notesText, "Later comment")
    XCTAssertEqual(undone.emphasisRects, card.emphasisRects)
    XCTAssertEqual(undone.excerptSegments, [a, b])
    XCTAssertEqual(try history.reverse(redoing: true, db: db), card.id)
    stored.highlightText = "Independent edit"
    try db.updateCard(stored)
    XCTAssertThrowsError(try history.reverse(redoing: false, db: db))
    card.highlightPicHash = "scan"
    XCTAssertTrue(HighlightPassage.passages(for: card, in: pdf).isEmpty)
  }

  @MainActor func testTransferredPageQuoteHighlightAndEdits() async throws {
    let db = try Database(inMemory: true)
    let book = try await library.importSource(samplePDF(), db: db)
    let original = try Data(contentsOf: library.source(book))
    let topic = try XCTUnwrap(db.allTopics().first)
    let card = NoteCard(topicId: topic.id, bookMD5: book.md5, highlightText: "Active recall",
                        notesText: "Keep these notes", startPage: 1)
    try db.insertCard(card)
    let (folder, missing) = try library.exportFolder(db: db, into: library.root)
    XCTAssertEqual(missing, 0)
    let restored = Library(stagingIn: library.root)
    let (copy, unavailable) = try restored.importFolder(folder)
    XCTAssertEqual(unavailable, 0)
    let imported = try XCTUnwrap(copy.getCard(id: card.id))
    let pages = Pages()
    pages.view.frame = CGRect(x: 0, y: 0, width: 390, height: 640)
    let wrongPage = NoteCard(topicId: topic.id, bookMD5: book.md5, highlightText: card.highlightText, startPage: 0)
    let otherBook = NoteCard(topicId: topic.id, bookMD5: "other", highlightText: card.highlightText, startPage: 1)
    pages.show(book, library: restored, cards: [imported, wrongPage, otherBook])
    let pdf = try XCTUnwrap(pages.view.document)
    let page = try XCTUnwrap(pdf.page(at: 1))
    let lines = try XCTUnwrap(pages.resolvedTextLines[card.id])
    let line = try XCTUnwrap(lines.first)
    XCTAssertEqual(lines, imported.lines(in: pdf))
    XCTAssertEqual(page.selection(for: line.bounds)?.string, card.highlightText)
    XCTAssertEqual(page.annotations.count, 1)
    XCTAssertEqual(pages.resolvedTextLines[wrongPage.id], [])
    XCTAssertNil(pages.resolvedTextLines[otherBook.id])
    XCTAssertTrue(try XCTUnwrap(copy.getCard(id: card.id)).highlightRects.isEmpty)
    pages.reveal(imported)
    pages.view.layoutIfNeeded()
    let point = pages.view.convert(CGPoint(x: line.bounds.midX, y: line.bounds.midY), from: page)
    XCTAssertEqual(pages.hits(at: point), [card.id])
    XCTAssertEqual(pages.owners(of: lines), [card.id])

    let passage = try XCTUnwrap(HighlightPassage.passages(for: imported, in: pdf, resolvedTextLines: lines).first)
    let word = try XCTUnwrap(pdf.findString("Active", withOptions: []).first)
    let resize = try XCTUnwrap(passage.edit(selection: word, in: pdf))
    try resize.apply(in: copy, forward: true)
    XCTAssertEqual(try copy.getCard(id: card.id)?.highlightText, "Active")
    try resize.apply(in: copy, forward: false)
    XCTAssertEqual(try copy.getCard(id: card.id)?.highlightRects, [])
    let more = try XCTUnwrap(pdf.findString("Review", withOptions: []).first)
    pages.view.setCurrentSelection(more, animate: false)
    let draft = try SelectionUse.passage.draft(imported, selection: pages.excerpt(topic: topic.id), books: [book], pdf: pdf)
    XCTAssertEqual(draft.excerptSegments.map(\.text), ["Active recall", "Review"])
    XCTAssertEqual(draft.excerptSegments.first?.rects, lines)
    XCTAssertEqual(draft.notesText, card.notesText)
    XCTAssertEqual(try Data(contentsOf: restored.source(book)), original)

    var changed = imported
    changed.highlightText = "Different wording"
    pages.mark([changed])
    XCTAssertEqual(pages.resolvedTextLines[card.id], [])
    XCTAssertTrue(pages.hits(at: point).isEmpty)
    XCTAssertTrue(page.annotations.isEmpty)
    let exclusions: [(inout NoteCard) -> Void] = [
      { $0.highlightPicHash = "image" },
      { $0.mediaType = "audio" }, { $0.videoStartTime = 2 }, { $0.startPage = nil },
      { $0.startPos = .zero }, { $0.endPage = 0 }, { $0.bookMD5 = nil },
      { $0.excerptSegments = [ExcerptSegment(text: "Original wording")] },
    ]
    for mutate in exclusions {
      var excluded = imported
      mutate(&excluded)
      XCTAssertTrue(excluded.lines(in: pdf).isEmpty)
    }
  }

  @MainActor func testEndpointOnlyImportedPassage() async throws {
    let db = try Database(inMemory: true)
    let book = try await library.importSource(samplePDF(), db: db)
    let topic = try XCTUnwrap(db.allTopics().first)
    let pages = Pages()
    pages.view.frame = CGRect(x: 0, y: 0, width: 390, height: 640)
    pages.show(book, library: library, cards: [])
    let pdf = try XCTUnwrap(pages.view.document)
    pages.query = "Active recall"
    try await waitForPDFFind(pages)
    var legacy = try pages.excerpt(topic: topic.id)
    let heading = try XCTUnwrap(legacy.highlightRects.first)
    legacy.startPos = CGPoint(x: heading.bounds.minX + 1, y: heading.bounds.midY)
    legacy.endPos = CGPoint(x: heading.bounds.maxX - 1, y: heading.bounds.midY)
    legacy.highlightRects = []
    try db.insertCard(legacy)
    let imported = try XCTUnwrap(db.getCard(id: legacy.id))
    let line = try XCTUnwrap(imported.lines(in: pdf).first)
    XCTAssertEqual(line.page, 1)
    XCTAssertEqual(line.x, heading.x, accuracy: 1)
    XCTAssertEqual(line.width, heading.width, accuracy: 1)
    pages.mark([imported])
    pages.reveal(imported)
    XCTAssertEqual(pages.page, 1)
    let page = try XCTUnwrap(pdf.page(at: line.page))
    let point = pages.view.convert(CGPoint(x: line.bounds.midX, y: line.bounds.midY), from: page)
    XCTAssertEqual(pages.hits(at: point), [legacy.id])
    XCTAssertEqual(pages.cardsOnPage(1, cards: [imported]).map(\.id), [legacy.id])
    pages.query = "recalling"
    try await waitForPDFFind(pages)
    XCTAssertThrowsError(try pages.emphasisEdits(topic: topic.id, selected: nil, cards: [imported], books: [book]))
    pages.query = "Active"
    try await waitForPDFFind(pages)
    let mark = try XCTUnwrap(pages.emphasisEdits(topic: topic.id, selected: nil, cards: [imported], books: [book]).first)
    try mark.apply(in: db, forward: true)
    XCTAssertEqual(try db.getCard(id: legacy.id)?.highlightRects, [])
    var moved = try XCTUnwrap(db.getCard(id: legacy.id))
    moved.endPos = moved.startPos
    try db.updateCard(moved)
    XCTAssertTrue(moved.lines(in: pdf).isEmpty)
    XCTAssertThrowsError(try mark.apply(in: db, forward: false))

    pages.query = "Field notes"
    try await waitForPDFFind(pages)
    let first = try pages.excerpt(topic: topic.id)
    let firstLine = try XCTUnwrap(first.highlightRects.first)
    let draft = try SelectionUse.passage.draft(imported, selection: first, books: [book], pdf: pdf)
    XCTAssertEqual(draft.excerptSegments.map(\.text), ["Active recall", "Field notes"])
    XCTAssertEqual(draft.excerptSegments.first?.rects, [line])
    XCTAssertEqual(draft.excerptSegments.last?.rects, first.highlightRects)

    var backwards = imported
    backwards.endPage = 0
    backwards.startPos = imported.endPos
    backwards.endPos = CGPoint(x: firstLine.bounds.minX + 1, y: firstLine.bounds.midY)
    let across = backwards.lines(in: pdf)
    XCTAssertEqual(across.first?.page, 0)
    XCTAssertEqual(across.last?.page, 1)
    XCTAssertGreaterThan(across.count, 2)
    backwards.highlightRects = [firstLine]
    XCTAssertEqual(backwards.lines(in: pdf), [firstLine])
    backwards.highlightRects = []
    backwards.endPage = Int.max
    XCTAssertTrue(backwards.lines(in: pdf).isEmpty)
    XCTAssertThrowsError(try SelectionUse.passage.draft(backwards, selection: first, books: [book], pdf: pdf))
    backwards.endPage = 0
    backwards.startPos = CGPoint(x: CGFloat.nan, y: 0)
    XCTAssertTrue(backwards.lines(in: pdf).isEmpty)
  }

  @MainActor func testPDFPassageEmphasis() async throws {
    let db = try Database(inMemory: true)
    let book = try await library.importSource(samplePDF(), db: db)
    let original = try Data(contentsOf: library.source(book))
    let topic = try XCTUnwrap(db.allTopics().first)
    let pages = Pages()
    pages.view.frame = CGRect(x: 0, y: 0, width: 390, height: 640)
    pages.show(book, library: library, cards: [])
    let pdf = try XCTUnwrap(pages.view.document)
    let page = try XCTUnwrap(pdf.page(at: 0))
    func select(_ phrase: String) throws {
      let text = try XCTUnwrap(page.string) as NSString
      let selection = try XCTUnwrap(page.selection(for: text.range(of: phrase)))
      pages.view.setCurrentSelection(selection, animate: false)
    }
    try select("Field notes")
    var owner = try pages.excerpt(topic: topic.id)
    let overlapping = try pages.excerpt(topic: topic.id)
    owner.emphasisList = ["notes"] // Older imports can have phrases without rectangles.
    try db.insertCard(owner)
    pages.mark([owner])
    XCTAssertEqual(pages.emphasisAnchors[0]?.count, 1)
    let legacy = try XCTUnwrap(pages.emphasisAnchors[0]?.first?.line)
    try select("Select a sentence")
    XCTAssertThrowsError(try pages.emphasisEdits(topic: topic.id, selected: owner.id, cards: [owner], books: [book]))
    try select("Field")
    var foreign = overlapping
    foreign.bookMD5 = "another PDF"
    let choices = try pages.emphasisEdits(topic: topic.id, selected: nil, cards: [owner, overlapping, foreign], books: [book])
    XCTAssertEqual(choices.map(\.card.id), [owner.id, overlapping.id])
    let add = try XCTUnwrap(choices.first)
    try add.apply(in: db, forward: true)
    var saved = try XCTUnwrap(db.getCard(id: owner.id))
    XCTAssertEqual(saved.emphasisList, ["notes", "Field"])
    XCTAssertEqual(saved.emphasisRects.count, 2)
    XCTAssertTrue(saved.emphasisRects.contains(legacy))
    saved.notesText = "Independent edit"
    try db.updateCard(saved)
    pages.mark([saved])
    XCTAssertEqual(page.annotations.compactMap { $0 as? DottedLineAnnotation }.count, 2)
    let field = try XCTUnwrap(saved.emphasisRects.first { $0 != legacy })
    let point = pages.view.convert(CGPoint(x: field.bounds.midX, y: field.y - 1), from: page)
    let remove = try XCTUnwrap(pages.removalEdits(at: point, cards: [saved], books: [book]).first)
    XCTAssertTrue(remove.removing)
    XCTAssertEqual(remove.phrase, "Field")
    XCTAssertEqual(remove.selection, [field])
    XCTAssertEqual(remove.phraseLines, [field])
    var other = overlapping
    other.emphasisList = ["Field"]
    pages.mark([saved, other])
    let hits = pages.removalEdits(at: point, cards: [saved, other], books: [book])
    XCTAssertEqual(Set(hits.map { $0.card.id }), [saved.id, other.id])
    XCTAssertTrue(hits.allSatisfy { $0.selection == [field] })
    try remove.apply(in: db, forward: true)
    XCTAssertEqual(try db.getCard(id: owner.id)?.emphasisRects, [legacy])
    XCTAssertThrowsError(try add.apply(in: db, forward: false))
    try remove.apply(in: db, forward: false)
    try add.apply(in: db, forward: false)
    let restored = try XCTUnwrap(db.getCard(id: owner.id))
    XCTAssertEqual(PassageMarks(restored), PassageMarks(owner))
    XCTAssertEqual(restored.notesText, "Independent edit")
    XCTAssertEqual(try Data(contentsOf: library.source(book)), original)
  }

  @MainActor func testPassageRoundTripAndNavigation() async throws {
    let db = try Database(inMemory: true)
    let book = try await library.importSource(samplePDF(), db: db)
    let topic = try XCTUnwrap(db.allTopics().first)
    let pages = Pages()
    pages.view.frame = CGRect(x: 0, y: 0, width: 390, height: 640)
    pages.show(book, library: library, cards: [])
    pages.query = "Active recall"
    try await waitForPDFFind(pages)
    XCTAssertEqual(pages.page, 1, "The page counter must follow the search match")
    var first = try pages.excerpt(topic: topic.id)
    first.notesText = "Keep this note"
    first.tags = ["Study"]
    try db.insertCard(first)
    pages.query = "Field notes"
    try await waitForPDFFind(pages)
    let second = try pages.excerpt(topic: topic.id)
    let draft = try SelectionUse.passage.draft(first, selection: second, books: [book])
    XCTAssertTrue(try XCTUnwrap(db.getCard(id: first.id)).excerptSegments.isEmpty)
    XCTAssertEqual(draft.highlightText, "Active recall\n\nField notes")
    XCTAssertEqual(draft.startPage, 0)
    XCTAssertEqual(draft.endPage, 1)
    XCTAssertEqual(draft.excerptSegments.first?.id, first.id)
    XCTAssertThrowsError(try SelectionUse.passage.draft(draft, selection: second, books: [book]))
    try db.updateCard(draft)
    var saved = try XCTUnwrap(db.getCard(id: first.id))
    XCTAssertEqual(saved.excerptSegments, draft.excerptSegments)
    XCTAssertEqual(saved.tags, first.tags)
    XCTAssertEqual(saved.notesText, first.notesText)
    pages.mark([saved])
    for index in 0...1 {
      XCTAssertEqual(pages.cardsOnPage(index, cards: [saved]).map(\.id), [saved.id])
    }
    pages.reveal(saved)
    XCTAssertEqual(pages.page, 1)
    pages.reveal(saved, at: second.highlightRects.first)
    XCTAssertEqual(pages.page, 0)
    saved.emphasisRects = saved.highlightRects
    saved.setPassages(Array(saved.excerptSegments.reversed()))
    XCTAssertEqual(saved.highlightText, "Field notes\n\nActive recall")
    saved.setPassages([saved.excerptSegments[0]])
    XCTAssertEqual(saved.emphasisRects, second.highlightRects)
    XCTAssertEqual(saved.highlightRects, second.highlightRects)
    XCTAssertEqual(saved.endPage, 0)
    pages.mark([saved])
    XCTAssertTrue(pages.cardsOnPage(1, cards: [saved]).isEmpty)
    XCTAssertTrue(try XCTUnwrap(pages.view.document?.page(at: 1)).annotations.isEmpty)
  }

  func testSelectionOwnershipAndCustomText() throws {
    let topic = UUID()
    let book = Document(title: "One", filePath: "one.pdf", md5: "abc1", totalPages: 2)
    let other = Document(title: "Two", filePath: "two.pdf", md5: "abc2", totalPages: 2)
    let line = HighlightRect(page: 1, x: 10, y: 10, width: 40, height: 12)
    let selection = NoteCard(
      topicId: topic, bookMD5: book.md5, highlightText: "Multi-\nline text clarifies this passage", startPage: 1,
      highlightRects: [line])
    var card = NoteCard(
      topicId: topic, bookMD5: "abc", title: "Old", highlightText: "My wording",
      notesText: "Comment")
    card.richComments = [RichNoteComment(text: "Comment", rtf: Data([1, 2]))]
    card.excerptSegments = [ExcerptSegment(text: "Original passage")]
    let books = [book, other]
    XCTAssertFalse(SelectionUse.passage.accepts(card, selection: selection, books: books))
    let legacy = try SelectionUse.passage.draft(card, selection: selection, books: [book])
    XCTAssertEqual(legacy.bookMD5, card.bookMD5)
    let titled = try SelectionUse.title.draft(card, selection: selection, books: books)
    XCTAssertEqual(titled.title, "Multiline text clarifies this passage")
    let noted = try SelectionUse.notes.draft(card, selection: selection, books: books)
    XCTAssertEqual(noted.notesText, "Comment\n\nMultiline text clarifies this passage")
    XCTAssertEqual(noted.richComments, card.richComments)
    XCTAssertEqual(noted.excerptSegments, card.excerptSegments)
    card.bookMD5 = other.md5
    XCTAssertFalse(SelectionUse.passage.accepts(card, selection: selection, books: books))
    card.bookMD5 = book.md5
    var merged = try SelectionUse.passage.draft(card, selection: selection, books: books)
    XCTAssertEqual(merged.highlightText, "My wording\n\nMultiline text clarifies this passage")
    XCTAssertTrue(merged.searchableText.contains("Original passage"))
    merged.setPassages([merged.excerptSegments[0]])
    XCTAssertEqual(merged.highlightText, "My wording\n\nMultiline text clarifies this passage")
    XCTAssertNil(merged.startPage)
    card.highlightPicHash = "image"
    XCTAssertFalse(SelectionUse.passage.accepts(card, selection: selection, books: books))
    XCTAssertFalse(
      SelectionUse.notes.accepts(NoteCard(topicId: UUID()), selection: selection, books: books))
  }
}

extension StudyTests {
  func testNotebookDividerGeometry() {
    XCTAssertEqual(NotebookDivider.centerY(height: 700), 518, accuracy: 0.01)
    XCTAssertEqual(NotebookDivider.centerY(height: 350), 206)
    XCTAssertEqual(NotebookDivider.centerY(height: 200), 100)
    XCTAssertNil(NotebookDivider.gripCenter(height: 173, below: 132))
    XCTAssertEqual(NotebookDivider.gripCenter(height: 176, below: 132), 154)
    XCTAssertEqual(NotebookDivider.gripCenter(height: 220, below: 176), 198)
    XCTAssertEqual(NotebookDivider.gripCenter(height: 700, below: 132), 518)
    XCTAssertEqual(NotebookDivider.touchSize, 44)
    let clearance = NotebookDivider.scrollClearance(height: 700, across: true)
    XCTAssertEqual(700 - clearance.belowVertical, 518 - 22 - 6)
    XCTAssertEqual(NotebookDivider.scrollClearance(height: 700, across: false).belowHorizontal, 56)
    let width = 2 * NotebookDivider.reach
    for x in stride(from: CGFloat(0), to: 44, by: 0.5) {
      XCTAssertEqual(NotebookDivider.tappedSide(x: x), true)
      XCTAssertEqual(NotebookDivider.tappedSide(x: width - x), false)
    }
    XCTAssertNil(NotebookDivider.tappedSide(x: width / 2))
  }

  func testWorkspaceBoundsAndRotation() {
    let phone = CGSize(width: 393, height: 690)
    let pad = CGSize(width: 744, height: 990)
    XCTAssertEqual(OutlineSplit(width: 901).width(240), 0)
    XCTAssertEqual(OutlineSplit(width: 902).width(240), 220)
    let narrowThree = PaneSplit(size: CGSize(width: 681, height: 500), across: true, fraction: 0.1, minimumDocumentWidth: 360)
    XCTAssertEqual(narrowThree.document, 360)
    XCTAssertEqual(narrowThree.available - narrowThree.document, 320)
    XCTAssertEqual(OutlineSplit(width: 1133).width(240), 240)
    XCTAssertEqual(OutlineSplit(width: 1133).width(500), 340)
    XCTAssertEqual(PaneSplit.initialMode(size: phone, hasSource: true), "Read")
    XCTAssertEqual(PaneSplit.initialMode(size: pad, hasSource: true), "Map")
    XCTAssertEqual(PaneSplit.initialMode(size: pad, hasSource: false), "Outline")
    XCTAssertEqual(PaneSplit.initialMode(size: CGSize(width: 700, height: 300), hasSource: true), "Map")
    XCTAssertFalse(PaneSplit.fits(phone, across: true))
    XCTAssertTrue(PaneSplit.fits(phone, across: false))
    XCTAssertTrue(PaneSplit.fits(pad, across: true))
    XCTAssertFalse(PaneSplit.fits(CGSize(width: 744, height: 300), across: false))
    let split = PaneSplit(size: pad, across: true, fraction: .nan)
    XCTAssertEqual(split.document, 371.5)
    XCTAssertEqual(split.moved(-500), 320)
    XCTAssertEqual(split.moved(500), 423)
    let ratio = split.fraction(after: 30)
    XCTAssertEqual(PaneSplit(size: pad, across: true, fraction: ratio).document, 401.5, accuracy: 0.01)
    let swapped = PaneSplit(size: pad, across: true, fraction: ratio, reversed: true)
    XCTAssertEqual(swapped.document, 401.5, accuracy: 0.01)
    XCTAssertEqual(swapped.cardsStart, 0)
    XCTAssertEqual(swapped.documentStart, 342.5, accuracy: 0.01)
    XCTAssertEqual(swapped.moved(swapped.documentDelta(30)), 371.5, accuracy: 0.01)
    let stacked = PaneSplit(size: phone, across: false, fraction: 0.9)
    XCTAssertEqual(stacked.document, 459)
    XCTAssertEqual(stacked.moved(-900), 230)
    XCTAssertEqual(PaneSplit(size: .zero, across: false, fraction: ratio).fraction(after: 2), 0.5)
  }
}

extension StudyTests {
  @MainActor func testImageRecognition() async throws {
    // Supply pixels alone. A PDF text layer cannot satisfy this test.
    let format = UIGraphicsImageRendererFormat()
    format.scale = 1
    format.opaque = true
    let renderer = UIGraphicsImageRenderer(size: CGSize(width: 960, height: 320), format: format)
    let blank = renderer.pngData { context in
      UIColor.white.setFill()
      context.fill(CGRect(x: 0, y: 0, width: 960, height: 320))
    }
    let data = renderer.pngData { _ in
      UIImage(data: blank)?.draw(at: .zero)
      "Notebook evidence".draw(
        at: CGPoint(x: 50, y: 95),
        withAttributes: [
          .font: UIFont.systemFont(ofSize: 76), .foregroundColor: UIColor.black,
        ])
    }
    let languages = try await ImageText.shared.languages()
    XCTAssertTrue(languages.contains("en-US"))
    let text = try await ImageText.shared.read(.crop(data))
    XCTAssertTrue(text.localizedCaseInsensitiveContains("evidence"), text)
    let key = try library.saveImage(data)
    let url = try XCTUnwrap(library.imageURL(key))
    let saved = try await ImageText.shared.read(.saved(url), language: "en-US")
    XCTAssertTrue(saved.localizedCaseInsensitiveContains("notebook"), saved)
    XCTAssertEqual(try Data(contentsOf: url), data)
    let empty = try await ImageText.shared.read(.crop(blank))
    XCTAssertEqual(empty, "")
    XCTAssertThrowsError(try ExcerptImage.crop(Data([0, 1])).pixels(limit: 200))
    XCTAssertLessThanOrEqual(try ExcerptImage.saved(url).pixels(limit: 200).width, 200)
    let db = try Database(inMemory: true)
    let topic = Topic(title: "Scans")
    try db.insertTopic(topic)
    let card = NoteCard(
      topicId: topic.id, title: "Scan", highlightText: text, startPage: 3, highlightPicHash: key)
    try db.insertCard(card)
    XCTAssertEqual(try db.searchCards(query: "evidence").map(\.id), [card.id])
    XCTAssertEqual(try db.getCard(id: card.id)?.highlightPicHash, key)
    XCTAssertEqual(try db.getCard(id: card.id)?.startPage, 3)
    let (folder, missing) = try library.exportFolder(db: db, into: library.root)
    XCTAssertEqual(missing, 0)
    let destination = Library(id: UUID())
    defer { try? FileManager.default.removeItem(at: destination.root) }
    let (copy, unavailable) = try destination.importFolder(folder)
    XCTAssertEqual(unavailable, 0)
    XCTAssertEqual(try copy.searchCards(query: "evidence").map(\.id), [card.id])
    XCTAssertEqual(try Data(contentsOf: XCTUnwrap(destination.imageURL(key))), data)
  }

  func testImageTextDraft() {
    XCTAssertEqual(
      ImageText.combining("  New\nline ", with: "Old", replace: false), "Old\n\nNew\nline")
    XCTAssertEqual(ImageText.combining("New", with: "Old", replace: true), "New")
    XCTAssertEqual(ImageText.combining(" ", with: "Old", replace: true), "Old")
    XCTAssertEqual(ImageText.combining("Old", with: "Old", replace: false), "Old")
  }
}

extension StudyTests {
  @MainActor func testChineseImageCrop() async throws {
    let supported = try await ImageText.shared.languages()
    let language = try XCTUnwrap(supported.first { $0.hasPrefix("zh-Hans") })
    let format = UIGraphicsImageRendererFormat()
    format.scale = 1
    let image = UIGraphicsImageRenderer(size: CGSize(width: 1100, height: 600), format: format)
      .image { context in
        UIColor.white.setFill()
        context.fill(CGRect(x: 0, y: 0, width: 1100, height: 600))
        let attributes: [NSAttributedString.Key: Any] = [
          .font: UIFont.systemFont(ofSize: 84), .foregroundColor: UIColor.black,
        ]
        "读书笔记 学习计划".draw(at: CGPoint(x: 70, y: 80), withAttributes: attributes)
        "Outside selection".draw(at: CGPoint(x: 70, y: 420), withAttributes: attributes)
      }
    let crop = try ImageExcerpt.cropped(
      XCTUnwrap(image.cgImage), unitRect: CGRect(x: 0, y: 0, width: 1, height: 0.5))
    let text = try await ImageText.shared.read(.crop(crop), language: language)
    XCTAssertTrue(text.replacingOccurrences(of: " ", with: "").contains("学习计划"), text)
    XCTAssertFalse(text.localizedCaseInsensitiveContains("Outside"))
  }
}

extension StudyTests {
  func testReferenceArrowsFollowTheDestinationWhenCardsMove() throws {
    let a = UUID(), b = UUID()
    let source = CGRect(x: 20, y: 20, width: 220, height: 70)
    let link = CardLink(topicId: UUID(), sourceCardId: a, targetCardId: b)
    for offset in [CGPoint(x: 0, y: 160), CGPoint(x: 320, y: 0), CGPoint(x: -310, y: 90)] {
      let target = source.offsetBy(dx: offset.x, dy: offset.y)
      let paths = ReferenceLinkGeometry.paths(links: [link], frames: [a: source, b: target])
      let geometry = try XCTUnwrap(paths[link.id])
      let arrow = geometry.arrow.boundingBoxOfPath
      XCTAssertFalse(arrow.intersects(target))
      XCTAssertTrue(target.insetBy(dx: -20, dy: -20).intersects(arrow))
      XCTAssertEqual(geometry.path.currentPoint, CGPoint(x: target.midX, y: target.midY))
    }
    XCTAssertTrue(ReferenceLinkGeometry.paths(links: [link], frames: [a: source]).isEmpty)
  }

  func testTextLinksAcrossNotebooks() throws {
    let db = try Database(inMemory: true)
    let a = Topic(title: "A"), b = Topic(title: "B")
    try db.insertTopic(a)
    try db.insertTopic(b)
    let target = NoteCard(topicId: b.id, title: "Evidence")
    try db.insertCard(target)
    let fragment = UUID()
    try db.recordImportedNoteAlias(fragment: fragment, owner: target.id)
    var source = NoteCard(topicId: a.id, notesText: "📖 中文 marginnote3app://note/\(fragment)")
    LinkField.notes.append(target, to: &source)
    let links = LinkField.notes.references(source)
    XCTAssertEqual(links.map(\.target), [fragment, target.id])
    LinkField.notes.replace(links[1], label: "参考", in: &source)
    LinkField.notes.replace(links[1], label: nil, in: &source) // stale range
    XCTAssertEqual(NoteTextLinks.displayText(source.notesText), "📖 中文 Open linked note\n参考")
    LinkField.notes.replace(links[0], label: nil, in: &source)
    XCTAssertEqual(LinkField.notes.references(source).map(\.label), ["参考"])
    LinkField.excerpt.append(target, to: &source)
    try db.insertCard(source)
    XCTAssertEqual(try db.getCard(id: source.id)?.highlightText, source.highlightText)
    XCTAssertTrue(try db.linksForTopic(id: a.id).isEmpty)
    XCTAssertTrue(NoteTextLinks.connections(in: [source, target]).isEmpty)
    let route = try LinkedDestination(fragment, db: db)
    XCTAssertEqual(route.topic.id, b.id)
    XCTAssertEqual(route.cardID, target.id)
    let old = try XCTUnwrap(LinkField.notes.references(source).first)
    LinkField.notes.replace(old, label: old.label, target: fragment, in: &source)
    XCTAssertEqual(LinkField.notes.references(source).first?.target, fragment)
    XCTAssertEqual(LinkField.notes.references(source).first?.label, "参考")
    try db.deleteCard(id: target.id)
    XCTAssertThrowsError(try LinkedDestination(fragment, db: db))
    XCTAssertThrowsError(try LinkedDestination(target.id, db: db))
  }

  func testTextLinesStaySeparateFromRelationsAndFormatting() throws {
    let topic = UUID()
    let target = NoteCard(topicId: topic, title: "Reference")
    var source = NoteCard(topicId: topic, notesText: target.deepLinkURL.absoluteString)
    source.richComments = [RichNoteComment(text: source.notesText, rtf: Data([1, 2]))]
    let original = source.notesText
    LinkField.notes.append(target, to: &source)
    LinkField.notes.replace(try XCTUnwrap(LinkField.notes.references(source).first), label: nil, in: &source)
    XCTAssertEqual(source.notesText, original)
    LinkField.excerpt.append(target, to: &source)
    let edges = NoteTextLinks.connections(in: [source, target])
    XCTAssertEqual(edges.map(\.targetCardId), [target.id])
  }
}

extension StudyTests {
  func testLinkedPreviewUsesProjectedParentsAndKeepsFoldsLocal() throws {
    let topic = UUID()
    let target = NoteCard(topicId: topic, title: "Review prompt")
    var root = NoteCard(topicId: topic, title: "Review branch", mindLinks: [target.id])
    root.isFolded = true
    let first = NoteCard(topicId: topic, title: "Child Map A", mindLinks: [root.id])
    let second = NoteCard(topicId: topic, title: "Child Map B", mindLinks: [root.id])
    let source = NoteCard(topicId: topic, title: "Active recall")
    let notes = [first, second, root, target, source]
    var preview = LinkedMapLayers(notes)
    XCTAssertEqual(preview.displayed.map(\.id), [first.id, second.id, source.id])
    preview.reveal(try XCTUnwrap(preview.match("PROMPT")))
    XCTAssertEqual(preview.current, first.id)
    XCTAssertEqual(preview.displayed.map(\.id), [root.id, target.id])
    XCTAssertFalse(preview.displayed[0].isFolded)
    XCTAssertEqual(preview.displayed[1].groupNoteId, root.id)
    preview.choose(second.id)
    preview.reveal(target.id)
    XCTAssertEqual(preview.current, second.id)
    preview.toggleFold(root.id)
    preview.reveal(source.id)
    XCTAssertNil(preview.current)
    preview.choose(first.id)
    XCTAssertTrue(preview.displayed[0].isFolded)
    preview.reveal(target.id)
    XCTAssertFalse(preview.displayed[0].isFolded)
    XCTAssertTrue(root.isFolded)
    XCTAssertNil(target.groupNoteId)
  }

  func testLayerRoundTrip() throws {
    let db = try Database(inMemory: true)
    let topic = Topic(title: "Notebook")
    try db.insertTopic(topic)
    let leaf = NoteCard(topicId: topic.id, title: "Evidence")
    let root = NoteCard(topicId: topic.id, title: "Idea", mindLinks: [leaf.id])
    try db.insertCard(root)
    try db.insertCard(leaf)
    var draft = LayerDraft()
    draft.name = " Research "
    draft.roots = [root.id]
    let id = try XCTUnwrap(draft.save(topic: topic.id, db: db))
    let anchor = try XCTUnwrap(db.getCard(id: id))
    XCTAssertEqual(anchor.title, "Child Map Research")
    let child = NoteCard(topicId: topic.id, title: "Child", groupNoteId: root.id)
    let extra = NoteCard(topicId: topic.id, title: "Another")
    for card in [child, extra] {
      try db.transaction {
        try db.insertCard(card)
        try LayerDraft.include(card, in: id, db: db)
      }
    }
    XCTAssertEqual(try db.getCard(id: id)?.mindLinks, [root.id, extra.id])
    XCTAssertThrowsError(try LayerDraft(anchor).save(topic: topic.id, db: db))
    let graph = try db.notebookGraph(id: topic.id)
    let projected = MindMapLayers.cards(in: id, all: graph.cards)
    XCTAssertEqual(Set(projected.map(\.id)), [child.id, extra.id, leaf.id, root.id])
    XCTAssertEqual(projected.first { $0.id == leaf.id }?.groupNoteId, root.id)
    try db.setMapPosition(CGPoint(x: 123, y: 234), for: XCTUnwrap(projected.first { $0.id == leaf.id }))
    XCTAssertNil(try db.getCard(id: leaf.id)?.groupNoteId)
    var updated = LayerDraft(try XCTUnwrap(db.getCard(id: id)))
    updated.name = "Results"
    updated.roots.reverse()
    XCTAssertEqual(try updated.save(topic: topic.id, db: db), id)
    var stored = try XCTUnwrap(db.getCard(id: id))
    XCTAssertEqual(stored.mindLinks, [extra.id, root.id])
    XCTAssertFalse(try StudySchedule.load(db).ids.contains(id))
    let deck = try db.createDeck(title: "Explicit")
    try db.addCardsToDeck(cardIds: [id], deckId: deck.id)
    XCTAssertEqual(try StudySchedule.load(db, deck: deck.id).ids, [id])
    let (folder, _) = try library.exportFolder(db: db, into: library.root)
    let destination = Library(id: UUID())
    defer { try? FileManager.default.removeItem(at: destination.root) }
    let (copy, _) = try destination.importFolder(folder)
    let transferred = try copy.notebookGraph(id: topic.id).cards
    XCTAssertEqual(MindMapLayers.anchors(in: transferred).first?.mindLinks, stored.mindLinks)
    XCTAssertEqual(MindMapLayers.layer(for: leaf.id, cards: transferred), id)
    XCTAssertEqual(try copy.getCard(id: leaf.id)?.mindPos, CGPoint(x: 123, y: 234))
    stored.notesText = "Keep this note"
    try db.updateCard(stored)
    XCTAssertNil(try LayerDraft(stored).save(topic: topic.id, db: db, dissolve: true))
    XCTAssertEqual(try db.getCard(id: id)?.notesText, stored.notesText)
    XCTAssertEqual(try db.getCard(id: root.id)?.mindLinks, [leaf.id])
    XCTAssertEqual(try db.getCard(id: child.id)?.groupNoteId, root.id)
    let all = try db.cardsForTopic(id: topic.id)
    XCTAssertEqual(MindMapLayers.cards(in: nil, all: all).count, 5)
  }

  func testLayerRejectsInvalidRootsAndRollsBack() throws {
    let db = try Database(inMemory: true)
    let topic = Topic(title: "Notebook"), other = Topic(title: "Other")
    try db.insertTopic(topic)
    try db.insertTopic(other)
    let foreign = NoteCard(topicId: other.id, title: "External")
    try db.insertCard(foreign)
    var draft = LayerDraft()
    draft.name = "Map"
    for roots in [[], [UUID()], [foreign.id]] {
      draft.roots = roots
      XCTAssertThrowsError(try draft.save(topic: topic.id, db: db))
    }
    let card = NoteCard(topicId: topic.id, title: "Draft")
    XCTAssertThrowsError(try db.transaction {
      try db.insertCard(card)
      try LayerDraft.include(card, in: UUID(), db: db)
    })
    XCTAssertTrue(try db.cardsForTopic(id: topic.id).isEmpty)
  }
}

extension StudyTests {
  func testDeletingMapRootPromotesBranchesOnlyInAnchors() throws {
    let db = try Database(inMemory: true)
    let topic = Topic(title: "Imported")
    try db.insertTopic(topic)
    let linked = NoteCard(topicId: topic.id, title: "Linked")
    let root = NoteCard(topicId: topic.id, title: "Root", mindLinks: [linked.id])
    let child = NoteCard(topicId: topic.id, title: "Child", groupNoteId: root.id)
    let anchor = NoteCard(topicId: topic.id, title: "Child Map 1", mindLinks: [root.id])
    let ordinary = NoteCard(topicId: topic.id, title: "Ordinary", mindLinks: [root.id])
    for card in [linked, root, child, anchor, ordinary] { try db.insertCard(card) }
    var history = MapHistory()
    history.record(try db.transaction { try db.removeNotebookCard(root) })
    XCTAssertEqual(try db.getCard(id: anchor.id)?.mindLinks, [linked.id, child.id])
    XCTAssertEqual(try db.getCard(id: ordinary.id)?.mindLinks, [])
    XCTAssertNil(try db.getCard(id: child.id)?.groupNoteId)
    XCTAssertEqual(try history.reverse(redoing: false, db: db), root.id)
    XCTAssertEqual(try db.getCard(id: anchor.id)?.mindLinks, [root.id])
    XCTAssertEqual(try db.getCard(id: ordinary.id)?.mindLinks, [root.id])
    XCTAssertEqual(try db.getCard(id: child.id)?.groupNoteId, root.id)
    XCTAssertEqual(try history.reverse(redoing: true, db: db), root.id)
    XCTAssertEqual(try db.getCard(id: anchor.id)?.mindLinks, [linked.id, child.id])
  }
}

extension StudyTests {
  func testBibliographyFilePreview() throws {
    let url = library.root.appending(path: "reading.bib")
    let original = """
    % Keep this header
    @string{press = "University Press"}
    @book{reading, title={Draft}, publisher=press, file={original.pdf}, custom={keep}}
    @article{other, title={Untouched}}
    """
    try Data(original.utf8).write(to: url)
    let entry = try BibTeXLibrary.entry("@book{reading,title={New},publisher={University Press},year={2026},file={mobile.pdf}}")
    let update = try ReferenceUpdate.preview(url, kind: .bibliography, citation: entry)
    XCTAssertEqual(try Data(contentsOf: url), Data(original.utf8))
    XCTAssertTrue(update.newText.contains("publisher=press"))
    XCTAssertTrue(update.newText.contains("file={original.pdf}"))
    XCTAssertTrue(update.newText.contains("custom={keep}"))
    try update.commit()
    let saved = try String(contentsOf: url, encoding: .utf8)
    XCTAssertTrue(saved.hasPrefix("% Keep this header"))
    XCTAssertTrue(saved.hasSuffix("@article{other, title={Untouched}}"))
    XCTAssertEqual(try BibTeXLibrary.load(url).entries.first?.year, "2026")
    let again = try ReferenceUpdate.preview(url, kind: .bibliography, citation: entry)
    XCTAssertEqual(again.before, again.after)
    let extra = try BibTeXLibrary.entry("@book{extra,title={More}}")
    let append = try ReferenceUpdate.preview(url, kind: .bibliography, citation: extra)
    XCTAssertNil(append.oldText)
    try append.commit()
    XCTAssertThrowsError(try again.commit())
    XCTAssertEqual(try BibTeXLibrary.load(url).entries.count, 3)
    try Data((saved + "\n" + entry.source).utf8).write(to: url)
    XCTAssertThrowsError(try ReferenceUpdate.preview(url, kind: .bibliography, citation: entry))
  }

  func testOrgFolderPreview() throws {
    let topic = Topic(title: "Reading")
    let entry = try BibTeXLibrary.entry("@book{reading,title={Reading}}")
    var card = NoteCard(topicId: topic.id)
    card.title = "New idea"
    let notebook = LiteratureNotebook(topic: topic, cards: [card], books: [])
    let kind = notebook.org(entry)
    let folder = library.root
    let placeholder = folder.appending(path: ".remote.org.icloud")
    try Data().write(to: placeholder)
    XCTAssertThrowsError(try ReferenceUpdate.preview(folder, kind: kind, citation: entry))
    try FileManager.default.removeItem(at: placeholder)
    let first = try ReferenceUpdate.preview(folder, kind: kind, citation: entry)
    XCTAssertNil(first.before)
    XCTAssertFalse(FileManager.default.fileExists(atPath: first.target.path))
    try first.commit()
    let renamed = folder.appending(path: "my-note.org")
    try FileManager.default.moveItem(at: first.target, to: renamed)
    let personal = ":PROPERTIES:\n:ROAM_REFS: cite:&reading\n:END:\n* My own heading\nHandwritten notes\n"
    try Data(personal.utf8).write(to: renamed)
    let update = try ReferenceUpdate.preview(folder, kind: kind, citation: entry)
    XCTAssertEqual(update.target.lastPathComponent, renamed.lastPathComponent)
    XCTAssertTrue(update.newText.contains("Handwritten notes"))
    XCTAssertTrue(update.newText.contains("New idea"))
    try update.commit()
    let again = try ReferenceUpdate.preview(folder, kind: kind, citation: entry)
    XCTAssertEqual(again.before, again.after)
    try Data(personal.utf8).write(to: renamed)
    XCTAssertThrowsError(try again.commit())
    XCTAssertEqual(try String(contentsOf: renamed, encoding: .utf8), personal)
    try Data(personal.utf8).write(to: first.target)
    XCTAssertThrowsError(try ReferenceUpdate.preview(folder, kind: kind, citation: entry))
    try FileManager.default.removeItem(at: renamed)
    try Data("Unrelated".utf8).write(to: first.target)
    XCTAssertThrowsError(try ReferenceUpdate.preview(folder, kind: kind, citation: entry))
  }
}


extension StudyTests {
  func testMapBranchActionsPreserveChildrenAndReviewHistory() throws {
    let db = try Database(inMemory: true)
    let topic = Topic(title: "Notebook")
    try db.insertTopic(topic)
    let parent = NoteCard(topicId: topic.id, title: "Parent")
    let card = NoteCard(topicId: topic.id, title: "Branch", groupNoteId: parent.id)
    let child = NoteCard(topicId: topic.id, title: "Child", groupNoteId: card.id)
    for value in [parent, card, child] { try db.insertCard(value) }
    try db.insertLink(CardLink(topicId: topic.id, sourceCardId: parent.id, targetCardId: card.id, label: "Old"))
    try db.insertLink(CardLink(topicId: topic.id, sourceCardId: parent.id, targetCardId: child.id, label: "Keep"))
    try db.insertReviewItem(ReviewItem(cardId: child.id, intervalDays: 8, repetitions: 3, dueDate: Date()))
    let prior = try db.reviewItem(cardId: child.id)
    XCTAssertThrowsError(try db.addBranch([card.id, UUID()], topic: topic.id, deck: nil, title: "Invalid"))
    XCTAssertTrue(try db.allDecks().isEmpty)
    try db.addBranch([card.id, child.id], topic: topic.id, deck: nil, title: "  Practice  ")
    let deck = try XCTUnwrap(db.allDecks().first)
    XCTAssertEqual(deck.title, "Practice")
    try db.addBranch([child.id], topic: topic.id, deck: deck.id, title: nil)
    XCTAssertEqual(try db.cardsForDeck(deckId: deck.id).count, 2)
    XCTAssertEqual(try db.reviewItem(cardId: child.id), prior)
    try db.insertReviewItem(ReviewItem(cardId: card.id, intervalDays: 17, repetitions: 4, dueDate: Date()))
    let review = try XCTUnwrap(db.reviewItem(cardId: card.id))
    let memberships = try db.memberships(of: card.id)
    let before = try Set(db.linksForTopic(id: topic.id))
    var history = MapHistory()
    var draft = card
    draft.title = "Not saved"
    history.record(try db.transaction { try db.removeNotebookCard(draft) })
    XCTAssertNil(try db.getCard(id: card.id))
    XCTAssertEqual(try db.getCard(id: child.id)?.groupNoteId, parent.id)
    XCTAssertEqual(try db.linksForTopic(id: topic.id).map(\.targetCardId), [child.id])
    XCTAssertEqual(try db.cardsForDeck(deckId: deck.id).map(\.id), [child.id])
    var edited = try XCTUnwrap(db.getCard(id: child.id))
    edited.notesText = "Later comment"
    try db.updateCard(edited)
    for _ in 0..<2 {
      XCTAssertEqual(try history.reverse(redoing: false, db: db), card.id)
      XCTAssertEqual(try db.getCard(id: card.id)?.title, "Branch")
      XCTAssertEqual(try db.getCard(id: child.id)?.notesText, edited.notesText)
      XCTAssertEqual(try db.getCard(id: child.id)?.groupNoteId, card.id)
      XCTAssertEqual(try Set(db.linksForTopic(id: topic.id)), before)
      XCTAssertEqual(try db.memberships(of: card.id), memberships)
      XCTAssertEqual(try db.reviewItem(cardId: card.id), review)
      XCTAssertEqual(try db.reviewItem(cardId: child.id), prior)
      XCTAssertEqual(try history.reverse(redoing: true, db: db), card.id)
      XCTAssertNil(try db.getCard(id: card.id))
      XCTAssertEqual(try db.getCard(id: child.id)?.groupNoteId, parent.id)
    }
  }

  func testDeleteHistoryRollsBackConflictingBranchChanges() throws {
    let db = try Database(inMemory: true)
    let topic = Topic(title: "Shared")
    try db.insertTopic(topic)
    let parent = NoteCard(topicId: topic.id, title: "Parent")
    let child = NoteCard(topicId: topic.id, title: "Child", groupNoteId: parent.id)
    let other = NoteCard(topicId: topic.id, title: "Other")
    for card in [parent, child, other] { try db.insertCard(card) }
    var history = MapHistory()
    history.record(try db.transaction { try db.removeNotebookCard(parent) })
    var moved = try XCTUnwrap(db.getCard(id: child.id))
    moved.groupNoteId = other.id
    try db.updateCard(moved)
    XCTAssertThrowsError(try history.reverse(redoing: false, db: db))
    XCTAssertNil(try db.getCard(id: parent.id))
    XCTAssertEqual(try db.getCard(id: child.id)?.groupNoteId, other.id)
    XCTAssertEqual(history.label(redoing: false), "Undo Delete Note")
    moved.groupNoteId = nil
    try db.updateCard(moved)
    XCTAssertEqual(try history.reverse(redoing: false, db: db), parent.id)
    let newLink = CardLink(topicId: topic.id, sourceCardId: parent.id, targetCardId: child.id)
    try db.insertLink(newLink)
    XCTAssertThrowsError(try history.reverse(redoing: true, db: db))
    XCTAssertEqual(try db.linksForTopic(id: topic.id), [newLink])
    XCTAssertEqual(try db.getCard(id: child.id)?.groupNoteId, parent.id)
    XCTAssertNotNil(try db.getCard(id: parent.id))
    XCTAssertEqual(history.label(redoing: true), "Redo Delete Note")
  }
}

extension StudyTests {
  @MainActor func testReadingOffsetRestoresAfterLayoutAndYieldsToNavigation() async throws {
    let db = try Database(inMemory: true)
    var book = try await library.importSource(samplePDF(), db: db)
    book.lastPageOffsetY = 122
    let pages = Pages()
    pages.show(book, library: library, cards: [])
    let host = ReaderPDFHost(pages.view)
    host.frame = CGRect(x: 0, y: 0, width: 375, height: 300)
    host.layoutIfNeeded()
    let restored = try XCTUnwrap(pages.view.visibleReadingPosition())
    XCTAssertEqual(restored.index, 0)
    XCTAssertEqual(restored.offset, 122, accuracy: 2)

    let next = Pages()
    next.show(book, library: library, cards: [])
    next.go(1)
    let secondHost = ReaderPDFHost(next.view)
    secondHost.frame = host.frame
    secondHost.layoutIfNeeded()
    XCTAssertNil(next.view.pendingReadingOffset)
    XCTAssertEqual(next.page, 1)
    next.show(book, library: library, cards: [], page: 0)
    XCTAssertEqual(try XCTUnwrap(next.view.visibleReadingPosition()).offset, 0, accuracy: 2)
  }

  @MainActor func testReopenAtTopOfLaterPageAfterFirstLayout() async throws {
    let db = try Database(inMemory: true)
    var book = try await library.importSource(samplePDF(), db: db)
    book.lastPageIndex = 1
    book.lastPageOffsetY = 0
    let pages = Pages()
    pages.show(book, library: library, cards: [])
    let host = ReaderPDFHost(pages.view)
    host.frame = CGRect(x: 0, y: 0, width: 375, height: 300)
    host.layoutIfNeeded()
    let restored = try XCTUnwrap(pages.view.visibleReadingPosition())
    XCTAssertEqual(restored.index, 1)
    XCTAssertEqual(restored.offset, 0, accuracy: 2)
  }

  @MainActor func testReadingOffsetSurvivesAViewportThatFitsTheEntirePDF() async throws {
    let db = try Database(inMemory: true)
    let book = try await library.importSource(samplePDF(), db: db)
    let pages = Pages()
    let view = pages.view
    let host = ReaderPDFHost(view)
    func resize(_ height: CGFloat) {
      host.frame = CGRect(x: 0, y: 0, width: 500, height: height)
      host.layoutIfNeeded()
      view.layoutIfNeeded()
    }
    resize(400)
    pages.show(book, library: library, cards: [])
    let pdf = try XCTUnwrap(view.document)
    let first = try XCTUnwrap(pdf.page(at: 0))
    let second = try XCTUnwrap(pdf.page(at: 1))
    view.autoScales = false
    view.scaleFactor = 1
    let top = first.bounds(for: .cropBox).maxY
    view.go(to: PDFDestination(page: first, at: CGPoint(x: 0, y: top - 90)))
    view.layoutIfNeeded()
    let start = try XCTUnwrap(view.readingPositionAtTop())
    XCTAssertEqual(start.offset, 90, accuracy: 2)
    resize(1350)
    XCTAssertEqual(try XCTUnwrap(view.readingPositionAtTop()).offset, 0, accuracy: 2)
    XCTAssertTrue(view.readingPage === first)
    var saved: Double?
    pages.schedulePositionSave { _, _, offset in saved = offset }
    pages.flushPosition { _, index, offset in
      XCTAssertEqual(index, 0)
      saved = offset
    }
    XCTAssertEqual(try XCTUnwrap(saved), start.offset, accuracy: 2)
    resize(400)
    XCTAssertEqual(try XCTUnwrap(view.readingPositionAtTop()).offset, start.offset, accuracy: 2)

    let scroll = try XCTUnwrap(view.documentView?.enclosingScroll)
    scroll.contentOffset.y += 60
    view.layoutIfNeeded()
    let moved = try XCTUnwrap(view.readingPositionAtTop())
    XCTAssertGreaterThan(moved.offset, start.offset + 40)
    resize(1350)
    resize(400)
    XCTAssertEqual(try XCTUnwrap(view.readingPositionAtTop()).offset, moved.offset, accuracy: 2)

    resize(1350)
    pages.go(1)
    resize(400)
    XCTAssertTrue(view.currentPage === second)

    // Reopen while both pages fit. The offset should take effect as
    // soon as the pane becomes short enough to scroll there again.
    var reopened = book
    reopened.lastPageOffsetY = try XCTUnwrap(saved)
    resize(1600)
    pages.show(reopened, library: library, cards: [])
    XCTAssertEqual(try XCTUnwrap(view.readingPositionAtTop()).offset, 0, accuracy: 2)
    resize(400)
    let restored = try XCTUnwrap(view.readingPositionAtTop())
    XCTAssertEqual(restored.index, 0)
    XCTAssertEqual(restored.offset, start.offset, accuracy: 2)
  }

  @MainActor func testSplitWidthChangeRefitsAfterManualZoom() async throws {
    let db = try Database(inMemory: true)
    let book = try await library.importSource(samplePDF(), db: db)
    let pages = Pages()
    let host = ReaderPDFHost(pages.view)
    host.frame = CGRect(x: 0, y: 0, width: 375, height: 500)
    host.layoutIfNeeded()
    pages.show(book, library: library, cards: [])
    pages.view.autoScales = false
    pages.view.scaleFactor = 2
    for width: CGFloat in [540, 290, 375] {
      host.frame.size.width = width
      host.layoutIfNeeded()
      XCTAssertEqual(pages.view.scaleFactor, pages.view.scaleFactorForSizeToFit, accuracy: 0.01)
    }
  }

  @MainActor func testResizeKeepsTheVisibleTailOfThePreviousPage() async throws {
    let db = try Database(inMemory: true)
    let book = try await library.importSource(samplePDF(), db: db)
    let pages = Pages()
    let view = pages.view
    let host = ReaderPDFHost(view)
    host.frame = CGRect(x: 0, y: 0, width: 375, height: 400)
    host.layoutIfNeeded()
    pages.show(book, library: library, cards: [])
    let pdf = try XCTUnwrap(view.document)
    let first = try XCTUnwrap(pdf.page(at: 0))
    let second = try XCTUnwrap(pdf.page(at: 1))
    view.autoScales = false
    view.scaleFactor = 1.2
    view.go(to: second)
    view.layoutIfNeeded()
    let scroll = try XCTUnwrap(view.documentView?.enclosingScroll)
    scroll.contentOffset.y -= 84
    view.layoutIfNeeded()
    let before = try XCTUnwrap(view.visibleReadingPosition())
    XCTAssertEqual(before.index, 0)
    XCTAssertTrue(view.currentPage === second)
    XCTAssertEqual(before.offset, first.bounds(for: .cropBox).height - 70, accuracy: 3)
    host.frame.size = CGSize(width: 442, height: 320)
    host.layoutIfNeeded()
    let after = try XCTUnwrap(view.visibleReadingPosition())
    XCTAssertEqual(after.index, before.index)
    XCTAssertEqual(after.offset, before.offset, accuracy: 2)

    // The host normally publishes this page through PDFViewPageChanged.
    pages.page = pdf.index(for: try XCTUnwrap(view.readingPage))
    XCTAssertEqual(pages.page, 1)
    pages.setDisplayMode(.singlePage)
    XCTAssertTrue(view.currentPage === second)
    pages.setDisplayMode(.continuous)
    XCTAssertTrue(view.readingPage === second)
    let returned = try XCTUnwrap(view.readingPositionAtTop())
    XCTAssertEqual(returned.index, before.index)
    XCTAssertEqual(returned.offset, before.offset, accuracy: 2)
    pages.go(0)
    pages.stepHistory(forward: false)
    XCTAssertEqual(pages.page, 1)
    XCTAssertTrue(view.readingPage === second)
    let history = try XCTUnwrap(view.readingPositionAtTop())
    XCTAssertEqual(history.index, before.index)
    XCTAssertEqual(history.offset, before.offset, accuracy: 2)
  }

  @MainActor func testTabRestoresActivePageAndVisibleTailOfPreviousPage() async throws {
    let db = try Database(inMemory: true)
    let book = try await library.importSource(samplePDF(), db: db)
    let other = try await library.importSource(samplePDF(numbered: true), db: db)
    let pages = Pages()
    let view = pages.view
    let host = ReaderPDFHost(view)
    host.frame = CGRect(x: 0, y: 0, width: 375, height: 350)
    host.layoutIfNeeded()
    pages.show(book, library: library, cards: [])
    pages.go(1)
    view.layoutIfNeeded()
    let scroll = try XCTUnwrap(view.documentView?.enclosingScroll)
    scroll.contentOffset.y -= 48
    view.layoutIfNeeded()
    let edge = try XCTUnwrap(view.visibleReadingPosition())
    XCTAssertEqual(edge.index, 0)
    XCTAssertEqual(pages.page, 1)
    pages.schedulePositionSave { _, _, _ in }
    pages.flushPosition { md5, index, offset in
      do { try db.updateDocumentPosition(md5: md5, pageIndex: index, pageOffsetY: offset) }
      catch { XCTFail(error.localizedDescription) }
    }
    var saved = try XCTUnwrap(db.getDocument(id: book.id))
    XCTAssertEqual(saved.lastPageIndex, 0)
    XCTAssertEqual(saved.lastPageOffsetY, edge.offset, accuracy: 2)
    // Drain the main-queue callback that publishes the active page after layout.
    func finishLayout() async {
      await withCheckedContinuation { continuation in
        DispatchQueue.main.async { continuation.resume() }
      }
    }
    let reopened = Pages()
    reopened.show(saved, library: library, cards: [])
    let newHost = ReaderPDFHost(reopened.view)
    newHost.frame = host.frame
    newHost.layoutIfNeeded()
    await finishLayout()
    XCTAssertEqual(reopened.page, 1)
    for _ in 0..<2 {
      pages.show(other, library: library, cards: [])
      XCTAssertEqual(view.document?.pageCount, 2)
      XCTAssertEqual(pages.page, 0)
      pages.show(saved, library: library, cards: [])
      await finishLayout()
      XCTAssertEqual(pages.page, 1)
      XCTAssertTrue(view.readingPage === view.document?.page(at: 1))
      let actual = try XCTUnwrap(view.visibleReadingPosition())
      XCTAssertEqual(actual.index, edge.index)
      XCTAssertEqual(actual.offset, edge.offset, accuracy: 2)
    }
    pages.show(saved, library: library, cards: [])
    pages.go(0)
    await finishLayout()
    XCTAssertEqual(pages.page, 0)
    pages.show(other, library: library, cards: [])
    saved.lastPageOffsetY = 75
    pages.show(saved, library: library, cards: [])
    await finishLayout()
    XCTAssertEqual(pages.page, 0)
    XCTAssertEqual(try XCTUnwrap(view.visibleReadingPosition()).offset, 75, accuracy: 2)
  }

  @MainActor func testResizePreservesOnlyAnOnscreenPassage() throws {
    try checkPassageResize(menuOpen: false)
  }

  @MainActor func testResizePreservesPassageWhileNoteMenuHidesStrip() throws {
    try checkPassageResize(menuOpen: true)
  }

  @MainActor private func checkPassageResize(menuOpen: Bool) throws {
    let view = NotebookPDFView()
    let host = ReaderPDFHost(view)
    host.frame = CGRect(x: 0, y: 0, width: 420, height: 600)
    let pdf = try XCTUnwrap(PDFDocument(url: samplePDF()))
    view.document = pdf
    host.layoutIfNeeded()
    view.autoScales = false
    view.scaleFactor = 1
    let first = try XCTUnwrap(pdf.page(at: 0))
    let second = try XCTUnwrap(pdf.page(at: 1))
    let title = try XCTUnwrap(pdf.findString("Active recall", withOptions: []).first)
    if menuOpen {
      let lines = PDFHighlightResolver.lineRects(from: title, document: pdf)
      let card = NoteCard(topicId: UUID(), highlightText: "Active recall", highlightRects: lines)
      let target = SavedPDFHighlight(card: card, segment: nil, lines: lines)
      host.selectionBar.configure(hasSelectedCard: false, covers: nil, perform: nil,
                                  saved: target, savedAction: { _, _ in })
      XCTAssertTrue(host.selectionBar.isHidden)
    } else {
      host.selectionBar.configure(hasSelectedCard: false, covers: nil, perform: { _ in })
      host.selectionBar.setDragSelection(title)
    }
    view.go(to: PDFDestination(page: first, at: CGPoint(x: 0, y: 160)))
    view.layoutIfNeeded()
    XCTAssertTrue(host.selectionBar.visiblePassage?.page === second)
    host.frame.size.height = 200
    host.layoutIfNeeded()
    XCTAssertTrue(first === view.topVisiblePage)
    XCTAssertTrue(view.bounds.contains(view.convert(title.bounds(for: second), from: second)))
    view.go(to: first)
    view.layoutIfNeeded()
    XCTAssertNil(host.selectionBar.visiblePassage)
    let before = view.convert(view.bounds.origin, to: first)
    host.frame.size.height = 310
    host.layoutIfNeeded()
    XCTAssertNil(host.selectionBar.visiblePassage)
    XCTAssertEqual(view.convert(view.bounds.origin, to: first).y, before.y, accuracy: 2)
  }

  @MainActor func testResizeKeepsZoomedReadingPointAndSelection() async throws {
    let db = try Database(inMemory: true)
    let book = try await library.importSource(samplePDF(), db: db)
    let pages = Pages()
    let view = pages.view
    let host = ReaderPDFHost(view)
    host.frame = CGRect(x: 0, y: 0, width: 365, height: 425)
    host.layoutIfNeeded()
    pages.show(book, library: library, cards: [])
    let pdf = try XCTUnwrap(view.document)
    let page = try XCTUnwrap(pdf.page(at: 1))
    let selection = try XCTUnwrap(pdf.findString("Active recall", withOptions: []).first)
    view.autoScales = false
    view.scaleFactor = 1.6
    view.setCurrentSelection(selection, animate: false)
    view.go(to: PDFDestination(page: page, at: CGPoint(x: 80, y: 420)))
    view.layoutIfNeeded()
    let before = view.convert(view.bounds.origin, to: page)
    let zoom = view.scaleFactor
    host.frame.size = CGSize(width: 520, height: 260)
    host.layoutIfNeeded()
    view.layoutIfNeeded()
    let after = view.convert(view.bounds.origin, to: page)
    XCTAssertTrue(view.currentPage === page)
    XCTAssertEqual(after.x, before.x, accuracy: 3)
    XCTAssertEqual(after.y, before.y, accuracy: 3)
    XCTAssertEqual(view.scaleFactor, zoom, accuracy: 0.01)
    XCTAssertEqual(view.currentSelection?.string, selection.string)
  }
}

extension StudyTests {
  func testBibliographyFileRoundTripAndConflict() throws {
    let url = library.root.appendingPathComponent("library.bib")
    let source = "% keep this comment\r\n@string{press = \"Test Press\"}\r\n"
      + "@book{reading, title={{TeX} notes}, publisher=press, file={book.pdf}}\r\n"
    try Data(source.utf8).write(to: url)
    let snapshot = try BibliographyFile.open(url)
    let original = try XCTUnwrap(snapshot.entries.first)
    var draft = try BibTeXEntryDraft(original)
    draft.fields.append(.init(name: "year", value: "2026"))
    let edited = try snapshot.applying(.save(draft.entry(), replacing: original))
    let saved = try XCTUnwrap(edited.entries.first)
    XCTAssertEqual(saved.fields["publisher"], "Test Press")
    XCTAssertEqual(saved.fields["file"], "book.pdf")
    XCTAssertTrue(saved.source.contains("publisher=press"))
    XCTAssertTrue(saved.source.contains("title={{TeX} notes}"))
    XCTAssertTrue(saved.matchesReferenceSearch("  2026 "))
    XCTAssertThrowsError(try edited.applying(.save(saved, replacing: nil)))
    let second = try BibTeXLibrary.entry("@article{second,title={Second}}")
    let added = try edited.applying(.save(second, replacing: nil))
    XCTAssertEqual(added.entries.map(\.key), ["reading", "second"])
    XCTAssertThrowsError(try edited.applying(.delete(saved)))
    let removed = try added.applying(.delete(second))
    XCTAssertEqual(removed.entries, [saved])
    XCTAssertTrue(String(decoding: removed.bytes, as: UTF8.self).hasPrefix("% keep this comment\r\n"))
    let external = Data(source.replacingOccurrences(of: "Test Press", with: "Other Press").utf8)
    try external.write(to: url)
    XCTAssertThrowsError(try removed.applying(.save(original, replacing: saved)))
    XCTAssertEqual(try Data(contentsOf: url), external)
    let pdf = library.root.appendingPathComponent("wrong.pdf")
    try external.write(to: pdf)
    XCTAssertThrowsError(try BibliographyFile.open(pdf))
  }

  @MainActor func testBibliographySelectionUsesFirstReadableFileAndCloseReturnsToFirstTab() async throws {
    let suite = UUID().uuidString
    let defaults = try XCTUnwrap(UserDefaults(suiteName: suite))
    defer { defaults.removePersistentDomain(forName: suite) }
    let urls = ["One.bib", "Two.bib", "Three.bibtex", "Four.bib"].map { library.root.appendingPathComponent($0) }
    for (index, url) in urls.enumerated() {
      try Data("@book{item\(index),title={Item \(index)}}".utf8).write(to: url)
    }
    let files = Bibliographies(defaults: defaults)
    try await files.open(urls[0])
    files.selectedKey = "item0"
    let missing = library.root.appendingPathComponent("Missing.bib")
    await files.openSelection([missing, urls[2], urls[1], urls[2], urls[3]])
    XCTAssertEqual(files.tabs.map(\.name), ["One.bib", "Three.bibtex", "Two.bib", "Four.bib"])
    XCTAssertEqual(files.file?.entries.first?.key, "item2")
    XCTAssertTrue(files.message?.contains("Missing.bib") == true)
    files.selectedKey = "item2"
    await files.openSelection([urls[0], urls[1]])
    XCTAssertEqual(files.selectedKey, "item0")
    XCTAssertEqual(files.tabs.count, 4)
    await files.openSelection([missing])
    XCTAssertEqual(files.selectedKey, "item0")
    let restored = Bibliographies(defaults: defaults)
    try await restored.select(restored.active)
    XCTAssertEqual(restored.selectedKey, "item0")
    try await restored.select(restored.tabs[1].id)
    XCTAssertEqual(restored.selectedKey, "item2")
    try await restored.close()
    XCTAssertEqual(restored.selectedKey, "item0")
    XCTAssertEqual(restored.file?.url.lastPathComponent, "One.bib")
    XCTAssertEqual(try BibliographyFile.open(urls[2]).entries.first?.key, "item2")
  }

  @MainActor func testISBNOpensMatchingTabWithoutEditingEitherFile() async throws {
    let first = library.root.appendingPathComponent("first.bib")
    let second = library.root.appendingPathComponent("second.bib")
    let source = Data("@book{local, title={Notes}, isbn={0-14-032872-6}}".utf8)
    try source.write(to: first)
    try Data().write(to: second)
    let files = Bibliographies(defaults: nil)
    await files.openSelection([second, first])
    do {
      _ = try await files.proposeIdentifier("9780140328722")
      XCTFail("Expected a checksum error")
    } catch ISBNLookup.LookupError.invalidISBN {}
    XCTAssertEqual(files.file?.url, second)
    let draft = try await files.proposeIdentifier("9780140328721")
    XCTAssertNil(draft)
    XCTAssertEqual(files.file?.url, first)
    XCTAssertEqual(files.selectedKey, "local")
    XCTAssertEqual(files.message, "This reference is already in first.bib.")
    XCTAssertEqual(try Data(contentsOf: first), source)
    XCTAssertEqual(try Data(contentsOf: second), Data())
  }

  @MainActor func testBibliographyTabsRestoreAndClose() async throws {
    let suite = UUID().uuidString
    let defaults = try XCTUnwrap(UserDefaults(suiteName: suite))
    defer { defaults.removePersistentDomain(forName: suite) }
    let first = library.root.appendingPathComponent("first.bib")
    let second = library.root.appendingPathComponent("second.bibtex")
    try Data("@book{first,title={One}}".utf8).write(to: first)
    try Data().write(to: second)
    let files = Bibliographies(defaults: defaults)
    try await files.open(first)
    files.selectedKey = "first"
    try await files.open(second)
    let empty = try XCTUnwrap(files.file)
    XCTAssertTrue(empty.entries.isEmpty)
    do {
      try await files.apply(.save(BibTeXLibrary.entry("@book{first,title={Duplicate}}"), replacing: nil), to: empty)
      XCTFail("A key in another open tab must be reserved.")
    } catch BibTeXError.duplicate(let key) { XCTAssertEqual(key, "first") }
    try await files.apply(.save(BibTeXLibrary.entry("@book{new,title={New}}"), replacing: nil), to: empty)
    XCTAssertEqual(files.selectedKey, "new")
    let proposal = try await files.proposal(ReferenceMetadata(fields: ["title": "One"]))
    XCTAssertNil(proposal)
    XCTAssertEqual(files.selectedKey, "first")
    try await files.open(first)
    XCTAssertEqual(files.tabs.count, 2)
    let restored = Bibliographies(defaults: defaults)
    try await restored.select(restored.active)
    XCTAssertEqual(restored.selectedKey, "first")
    XCTAssertEqual(restored.file?.entries.first?.title, "One")
    try await restored.close()
    XCTAssertEqual(restored.selectedKey, "new")
    XCTAssertEqual(restored.file?.entries.first?.title, "New")
    try await restored.close()
    XCTAssertNil(restored.active)
    XCTAssertTrue(Bibliographies(defaults: defaults).tabs.isEmpty)
    XCTAssertEqual(try BibliographyFile.open(first).entries.count, 1)
  }
}

extension StudyTests {
  @MainActor func testReferenceEditorSizingFollowsAvailableSpace() {
    let panel = ReferenceEntryEditor.panelSize
    XCTAssertEqual(panel, CGSize(width: 630, height: 530))
    func layout(_ width: CGFloat, _ height: CGFloat, font: CGFloat = 13) -> ReferenceEntryEditor.Layout {
      ReferenceEntryEditor.Layout(size: CGSize(width: width, height: height), font: font)
    }
    let full = layout(panel.width, panel.height)
    XCTAssertEqual(full.inset, 20)
    XCTAssertEqual(full.nameWidth, 132)
    XCTAssertTrue(full.pinHeader)
    XCTAssertFalse(full.stacked)
    let phone = layout(377, 530)
    XCTAssertEqual(phone.nameWidth, 132)
    XCTAssertFalse(phone.stacked)
    let compact = layout(304, 530)
    XCTAssertFalse(compact.stacked)
    XCTAssertLessThan(compact.nameWidth, full.nameWidth)
    XCTAssertTrue(layout(377, 530, font: 21).stacked)
    let rotated = layout(630, 130, font: 21)
    XCTAssertFalse(rotated.stacked)
    XCTAssertFalse(rotated.pinHeader)
    XCTAssertTrue(rotated.short)
    XCTAssertEqual(rotated.nameWidth, full.nameWidth)
    XCTAssertTrue(rotated.inlineLabels)
    XCTAssertGreaterThan(rotated.typeWidth, rotated.nameWidth)
    XCTAssertFalse(layout(377, 130, font: 21).inlineLabels)
    XCTAssertFalse(full.inlineLabels)
  }

  @MainActor func testLinkedMapOffersItsGrantedPDFThenReusesTheImportedDocument() async throws {
    let store = Store(bibliographies: Bibliographies(defaults: nil))
    let db = try Database(inMemory: true)
    store.db = db
    store.library = library
    let topic = Topic(title: "Notes")
    try db.insertTopic(topic)
    try store.refresh()
    let file = library.root.appending(path: "book.bib")
    try Data().write(to: file)
    let pdf = try samplePDF()
    let entry = try BibTeXLibrary.entry("@book{reading,title={Reading}}")
    try await store.bibliographies.open(file)
    let snapshot = try XCTUnwrap(store.bibliographies.file)
    try await store.bibliographies.apply(.save(entry, replacing: nil), to: snapshot, pdf: pdf)
    try db.chooseStudyNotebook(topic.id, bibliography: file, key: entry.key)
    let linked = try await store.studyTarget(entry, in: file)
    XCTAssertEqual(linked.topic?.id, topic.id)
    XCTAssertEqual(linked.primaryAction, .addPDF(pdf))
    XCTAssertTrue(try db.documentsForTopic(id: topic.id).isEmpty)
    let book = try await library.importSource(pdf, db: db, topic: topic.id)
    let route = try store.openReference(entry, in: file, target: linked, imported: book)
    XCTAssertTrue(route.split)
    XCTAssertEqual(route.topic, topic.id)
    let reopened = try await store.studyTarget(entry, in: file)
    XCTAssertEqual(reopened.primaryAction, .openDocument)
    XCTAssertEqual(reopened.document?.id, book.id)
    XCTAssertEqual(try db.documentsForTopic(id: topic.id).map(\.id), [book.id])
  }

  @MainActor func testReferencePDFGrantFollowsSavedEntry() async throws {
    let suite = UUID().uuidString
    let defaults = try XCTUnwrap(UserDefaults(suiteName: suite))
    defer { defaults.removePersistentDomain(forName: suite) }
    let file = library.root.appending(path: "reading.bib")
    let pdf = try samplePDF()
    try Data().write(to: file)
    let files = Bibliographies(defaults: defaults)
    try await files.open(file)
    let original = try XCTUnwrap(files.file)
    let entry = try BibTeXLibrary.entry("@book{reading,title={Reading}}")
    try await files.apply(.save(entry, replacing: nil), to: original, pdf: pdf)
    XCTAssertFalse(try String(contentsOf: file, encoding: .utf8).contains(pdf.path))
    let restored = Bibliographies(defaults: defaults)
    try await restored.select(restored.active)
    let resolved = await restored.attachment(in: file, key: entry.key)
    XCTAssertEqual(resolved?.standardizedFileURL, pdf.standardizedFileURL)
    let other = await restored.attachment(in: library.root.appending(path: "other.bib"), key: entry.key)
    XCTAssertNil(other)
    let snapshot = try XCTUnwrap(restored.file)
    try await restored.apply(.delete(XCTUnwrap(snapshot.entries.first)), to: snapshot)
    let removed = await Bibliographies(defaults: defaults).attachment(in: file, key: entry.key)
    XCTAssertNil(removed)
    XCTAssertTrue(FileManager.default.fileExists(atPath: pdf.path))
  }

  @MainActor func testWindowReferenceSearchRestoresSelection() async throws {
    struct ShelfHost: View {
      let files: Bibliographies
      @State private var query = ""

      var body: some View {
        NavigationStack {
          GeometryReader { bounds in
            ReferenceShelf(files: files, query: $query, searchPresented: .constant(false),
                           wide: bounds.size.width >= 600,
                           short: bounds.size.height < 500)
          }
        }
      }
    }

    let scene = try XCTUnwrap(UIApplication.shared.connectedScenes.compactMap { $0 as? UIWindowScene }.first)
    let previous = scene.keyWindow
    let window = UIWindow(windowScene: scene)
    defer { window.isHidden = true; previous?.makeKey() }
    let files = Bibliographies(defaults: nil)
    let store = Store(bibliographies: files)
    store.db = try Database(inMemory: true)
    store.library = library
    let url = library.root.appendingPathComponent("Reading.bib")
    let rows = (1...40).map { "@book{coast\($0), title={Coastal research \($0)}, year={2023}}\n" }
    try Data((rows.joined() + "@book{reading, title={Field notes}, author={Study Author}}").utf8).write(to: url)
    try await files.open(url)
    let shelf = ShelfHost(files: files).environmentObject(store).environmentObject(LiteratureFolder(defaults: nil))
    window.rootViewController = UIHostingController(rootView: shelf)
    window.makeKeyAndVisible()

    func descendants(_ view: UIView) -> [UIView] {
      if view is UITextField { return [view] }
      return [view] + view.subviews.flatMap { descendants($0) }
    }
    func list() -> UIScrollView? {
      descendants(window).compactMap { $0 as? UIScrollView }.max { $0.contentSize.height < $1.contentSize.height }
    }
    func settle(_ stage: String, until ready: () -> Bool) async throws {
      var stable = 0
      for _ in 0..<60 {
        try await Task.sleep(for: .milliseconds(50))
        window.layoutIfNeeded()
        stable = ready() ? stable + 1 : 0
        if stable == 10 { return }
      }
      XCTFail("Reference list did not settle \(stage), content size \(String(describing: list()?.contentSize))")
    }
    // ReferenceShelf reloads the active file on appearance. Its first
    // transient text field can be replaced while that read completes.
    try await settle("after reopening") { !files.busy && (list()?.contentSize.height ?? 0) > 1800 }
    let field = try XCTUnwrap(descendants(window).compactMap { $0 as? UITextField }.first)
    XCTAssertTrue(field.becomeFirstResponder())
    try await settle("with keyboard") { field.window === window && field.isFirstResponder }
    field.insertText("Study Author")
    try await settle("while filtering") { field.isFirstResponder && (list()?.contentSize.height ?? .infinity) < 200 }
    XCTAssertEqual(field.text, "Study Author")
    // Narrow windows replace the list with the detail when a row is selected.
    let split = window.bounds.width >= 600
    if split { files.selectedKey = "reading" }
    field.selectAll(nil)
    field.deleteBackward()
    _ = field.resignFirstResponder()
    // On hardware the final scroll offset can arrive before the keyboard
    // finishes animating the two panes. Check the settled window as well.
    try await settle("after clearing") {
      guard !field.isFirstResponder, let list = list(), list.contentSize.height > 1800 else { return false }
      return !split || list.bounds.maxY >= list.contentSize.height - 2
    }
    XCTAssertEqual(field.text, "")
    XCTAssertEqual(files.selectedKey, split ? "reading" : nil)
    if split {
      let panes = descendants(window).compactMap { $0 as? UIScrollView }
        .map { $0.convert($0.bounds, to: window) }
      let detail = try XCTUnwrap(panes.first { $0.minX > window.bounds.width * 0.4 && $0.height > 100 })
      let search = field.convert(field.bounds, to: window)
      // The landscape phone shares Literature Folder with the file
      // actions. Taller windows put it in its own 44-point row.
      let short = window.bounds.inset(by: window.safeAreaInsets).height < 500
      let headerRows: CGFloat = short ? 2 : 3
      XCTAssertGreaterThanOrEqual(detail.minY, window.safeAreaInsets.top + headerRows * 44 - 1)
      XCTAssertLessThanOrEqual(detail.minY, search.midY)
      XCTAssertGreaterThanOrEqual(detail.minX, search.maxX)
    }
    let image = UIGraphicsImageRenderer(bounds: window.bounds).image { _ in
      window.drawHierarchy(in: window.bounds, afterScreenUpdates: true)
    }
    let shot = XCTAttachment(image: image)
    shot.name = "Reference search in app"
    shot.lifetime = .keepAlways
    add(shot)
  }

  @MainActor func testReferenceNotebookSearchLeavesRoomForResultsAboveKeyboard() async throws {
    let scene = try XCTUnwrap(UIApplication.shared.connectedScenes.compactMap { $0 as? UIWindowScene }.first)
    let previous = scene.keyWindow
    let window = UIWindow(windowScene: scene)
    defer { window.isHidden = true; previous?.makeKey() }
    let topic = Topic(title: "Winter")
    let picker = ReferenceNotebookPicker(topics: [topic], cardCounts: [:], selectedID: topic.id,
                                         canReset: true) { _ in XCTFail("Typing must not save a link") }
    // Leave only the height above a landscape phone keyboard, even with a hardware keyboard.
    window.rootViewController = UIHostingController(rootView: picker.frame(height: 156))
    window.makeKeyAndVisible()
    func find<T: UIView>(_ type: T.Type, in view: UIView) -> T? {
      if let match = view as? T { return match }
      // UITextField has its own single-line scroll view.
      if view is UITextField { return nil }
      return view.subviews.lazy.compactMap { find(type, in: $0) }.first
    }
    func settle() async throws {
      window.layoutIfNeeded()
      try await Task.sleep(for: .milliseconds(100))
      window.layoutIfNeeded()
    }
    try await settle()
    let field = try XCTUnwrap(find(UITextField.self, in: window))
    XCTAssertTrue(field.becomeFirstResponder())
    try await settle()
    field.insertText("win")
    try await settle()
    XCTAssertTrue(field.isFirstResponder)
    XCTAssertEqual(field.text, "win")
    let results = try XCTUnwrap(find(UIScrollView.self, in: window))
    XCTAssertGreaterThanOrEqual(results.bounds.height, 46)
    XCTAssertLessThanOrEqual(field.convert(field.bounds, to: window).maxY,
                             results.convert(results.bounds, to: window).minY)
    XCTAssertTrue(field.resignFirstResponder())
    try await settle()
    XCTAssertEqual(find(UITextField.self, in: window)?.text, "win")
  }

  @MainActor func testDocumentBibliographyUsesGrantedFilesWithoutChangingSelection() async throws {
    let db = try Database(inMemory: true)
    let book = try await library.importSource(samplePDF(), db: db)
    let topic = Topic(title: "Reader")
    try db.insertTopic(topic)
    let files = Bibliographies(defaults: nil)
    let active = library.root.appending(path: "Active.bib")
    let reading = library.root.appending(path: "Reading.bib")
    let pdf = library.source(book)
    try Data("@book{key,title={Wrong file},file={/other/\(pdf.lastPathComponent)}}".utf8).write(to: active)
    try Data("""
      @book{key,title={Saved}}
      @book{map,title={Map only}}
      @book{attachment,title={Attached},file={\(pdf.path)}}
      """.utf8).write(to: reading)
    try await files.open(active)
    files.selectedKey = "key"
    let original = files.active
    func entries(single: Bool = false) async throws -> [String] {
      try await files.bibliography(for: book, database: db, topicID: topic.id,
        includesNotebookLink: single, localPDF: pdf).map { $0.entry.title }
    }
    let empty = try await entries()
    XCTAssertTrue(empty.isEmpty)
    try db.saveReferenceStudyLink(.init(topicID: topic.id), bibliography: reading, key: "map")
    do {
      _ = try await entries(single: true)
      XCTFail("A database path cannot grant access to a readable file")
    } catch { XCTAssertTrue(error.localizedDescription.contains("Reading.bib")) }
    try await files.open(reading)
    try await files.select(original)
    let attached = try await entries()
    XCTAssertEqual(attached, ["Attached"])
    let single = try await entries(single: true)
    XCTAssertEqual(single, ["Map only"])
    for key in ["missing", "key"] {
      try db.saveReferenceStudyLink(.init(topicID: topic.id, bookMD5: book.md5), bibliography: reading, key: key)
    }
    let linked = try await entries(single: true)
    XCTAssertEqual(linked, ["Saved", "Map only"])
    XCTAssertEqual(files.active, original)
    XCTAssertEqual(files.selectedKey, "key")
    XCTAssertNil(try db.citation(topic: topic.id))
  }

  @MainActor func testReferenceStudyNavigation() async throws {
    let db = try Database(inMemory: true)
    let book = try await library.importSource(samplePDF(), db: db)
    let store = Store()
    store.library = library
    store.db = db
    let empty = Topic(title: "Separate map")
    try db.insertTopic(empty)
    try store.refresh()
    let entry = try BibTeXLibrary.entry("@book{key,title={Field notes},file={/desktop/private.pdf}}")
    let file = library.root.appending(path: "reading.bib")
    let automatic = try await store.studyTarget(entry, in: file)
    XCTAssertEqual(automatic.document?.id, book.id)
    XCTAssertNil(automatic.attachment)
    XCTAssertFalse(automatic.isSaved)
    let opened = try store.openReference(entry, in: file, target: automatic)
    XCTAssertTrue(opened.split)
    XCTAssertEqual(try db.referenceStudyLink(bibliography: file, key: entry.key)?.bookMD5, book.md5)
    XCTAssertNil(try db.citation(topic: opened.topic))

    try db.saveReferenceStudyLink(.init(topicID: empty.id), bibliography: file, key: entry.key)
    let map = try await store.studyTarget(entry, in: file)
    XCTAssertTrue(map.isSaved)
    XCTAssertNil(map.document)
    XCTAssertFalse(try store.openReference(entry, in: file, target: map).split)
    let located = try await library.importSource(samplePDF(), db: db, topic: empty.id)
    let route = try store.openReference(entry, in: file, target: map, imported: located)
    XCTAssertEqual(route.topic, empty.id)
    XCTAssertTrue(route.split)
    XCTAssertEqual(try db.getTopic(id: empty.id)?.lastDocumentMD5, located.md5)
    let remembered = try await store.studyTarget(entry, in: file)
    XCTAssertEqual(remembered.document?.id, located.id)
    try FileManager.default.removeItem(at: library.source(located))
    let missing = try await store.studyTarget(entry, in: file)
    XCTAssertNil(missing.document)
    XCTAssertFalse(try store.openReference(entry, in: file, target: missing).split)
    XCTAssertEqual(try db.referenceStudyLink(bibliography: file, key: entry.key)?.bookMD5, located.md5)
  }
}

extension StudyTests {
  @MainActor func testPDFSelectionOnEitherSideOfDismissal() {
    var events: [String] = []
    let early = ReferenceFileDelivery()
    early.selected { events.append("early") }
    XCTAssertTrue(events.isEmpty)
    early.didDismiss()
    early.didDismiss()
    XCTAssertEqual(events, ["early"])
    let cancelled = ReferenceFileDelivery()
    cancelled.didDismiss()
    let late = ReferenceFileDelivery()
    late.didDismiss()
    late.selected { events.append("late") }
    XCTAssertEqual(events, ["early", "late"])
  }
}

extension StudyTests {
  func testLiteratureNoteCreationRenameAndConflicts() throws {
    let entry = try BibTeXLibrary.entry("@book{reading,title={Field notes}}")
    let note = try LiteratureNote.open(in: library.root, entry: entry, kind: .book)
    XCTAssertTrue(note.name.hasSuffix("-field_notes.org"))
    XCTAssertTrue(note.text.contains(":reading:book:literature:"))
    XCTAssertTrue(note.text.contains(":ROAM_REFS: cite:&reading"))
    let original = library.root.appending(path: note.name)
    let renamed = library.root.appending(path: "handwritten.org")
    let personal = ":PROPERTIES:\r\n:ROAM_REFS: cite:&reading\r\n:END:\r\nMy notes\r\n"
    try note.save(personal)
    try FileManager.default.moveItem(at: original, to: renamed)
    XCTAssertThrowsError(try note.save(note.text))
    let reopened = try LiteratureNote.open(in: library.root, entry: entry, kind: .video)
    XCTAssertEqual(reopened.name, "handwritten.org")
    XCTAssertEqual(reopened.text, personal)
    XCTAssertEqual(try Data(contentsOf: renamed), Data(personal.utf8))
    XCTAssertThrowsError(try reopened.save("Lost the citation"))
    try reopened.save(personal + "More\n")
    let edited = try Data(contentsOf: renamed)
    XCTAssertEqual(edited, Data((personal + "More\r\n").utf8))
    XCTAssertThrowsError(try reopened.save(personal + "Stale"))
    XCTAssertEqual(try Data(contentsOf: renamed), edited)
    try edited.write(to: original)
    XCTAssertThrowsError(try LiteratureNote.open(in: library.root, entry: entry, kind: .book))
    try FileManager.default.removeItem(at: original)
    try Data().write(to: library.root.appending(path: ".remote.org.icloud"))
    XCTAssertThrowsError(try LiteratureNote.open(in: library.root, entry: entry, kind: .book))
  }

  @MainActor func testLiteratureFolderRestoresVideoNote() async throws {
    let suite = UUID().uuidString
    let defaults = try XCTUnwrap(UserDefaults(suiteName: suite))
    defer { defaults.removePersistentDomain(forName: suite) }
    await LiteratureFolder(defaults: defaults).choose(library.root)
    let restored = LiteratureFolder(defaults: defaults)
    await restored.restore()
    let folder = try XCTUnwrap(restored.url)
    let entry = try BibTeXLibrary.entry("@misc{lecture,title={Lecture}}")
    let note = try LiteratureNote.open(in: folder, entry: entry, kind: .video)
    XCTAssertTrue(note.text.contains(":lecture:video:literature:"))
    XCTAssertTrue(FileManager.default.fileExists(atPath: library.root.appending(path: note.name).path))
    XCTAssertEqual(try LiteratureNote.open(in: folder, entry: entry, kind: .book).bytes, note.bytes)
  }
}

extension StudyTests {
  @MainActor func testNativePackageKeepsSourceCardsImagesAndReview() async throws {
    let input = try sampleMarginNote(in: library.root)
    let bytes = try Data(contentsOf: input)
    let next = Library(id: UUID())
    defer { try? FileManager.default.removeItem(at: next.root) }
    let (_, missing) = try await next.importMarginNote(input)
    XCTAssertEqual(missing, 0)
    let db = try next.open()
    let topic = try XCTUnwrap(db.allTopics().first)
    XCTAssertEqual(topic.title, "Archive notebook")
    let book = try XCTUnwrap(db.allDocuments().first)
    XCTAssertEqual(PDFDocument(url: next.source(book))?.pageCount, 2)
    XCTAssertEqual(book.filePath, next.source(book).lastPathComponent)
    let cards = try db.cardsForTopic(id: topic.id)
    XCTAssertEqual(cards.count, 2)
    let card = try XCTUnwrap(cards.first { $0.title == "Archive card" })
    XCTAssertEqual(card.startPage, 1)
    XCTAssertEqual(try db.reviewItem(cardId: card.id)?.repetitions, 3)
    XCTAssertEqual(cards.first { $0.title == "Linked card" }?.groupNoteId, card.id)
    XCTAssertTrue(try db.linksForTopic(id: topic.id).isEmpty)
    let image = try XCTUnwrap(next.imageURL(XCTUnwrap(card.highlightPicHash)))
    XCTAssertNotNil(UIImage(contentsOfFile: image.path))
    do { _ = try await next.importMarginNote(input); XCTFail("Expected package import to fail") } catch {}
    XCTAssertEqual(try Data(contentsOf: XCTUnwrap(next.originalPackage)), bytes)
    XCTAssertEqual(try Data(contentsOf: input), bytes)
  }

  @MainActor func testMarginNoteBackupDirectoryAndZippedDelivery() async throws {
    let fm = FileManager.default
    let input = try sampleMarginNote(in: library.root, extraPath: "Other/attachment.bin")
    let folder = library.root.appending(path: "Full Backup.marginbackupall", directoryHint: .isDirectory)
    try fm.createDirectory(at: folder, withIntermediateDirectories: false)
    let files = try Library.unpack(input, into: folder)
    let zip = library.root.appending(path: "Compressed.marginbackupall")
    try fm.copyItem(at: input, to: zip)
    for source in [folder, zip] {
      let next = Library(id: UUID())
      defer { try? fm.removeItem(at: next.root) }
      let (db, missing) = try await next.importMarginNote(source)
      XCTAssertEqual(missing, 0)
      let topic = try XCTUnwrap(db.allTopics().first)
      XCTAssertEqual(try db.cardsForTopic(id: topic.id).count, 2)
      let book = try XCTUnwrap(db.allDocuments().first)
      XCTAssertEqual(PDFDocument(url: next.source(book))?.pageCount, 2)
      let original = try XCTUnwrap(next.originalPackage)
      if source == zip {
        XCTAssertEqual(try Data(contentsOf: original), try Data(contentsOf: input))
      } else {
        XCTAssertEqual(original.lastPathComponent, "Full Backup.marginbackupall.zip")
        let check = next.root.appending(path: "Check")
        try fm.createDirectory(at: check, withIntermediateDirectories: false)
        XCTAssertEqual(try Library.unpack(original, into: check).count, files.count)
        for path in ["Notebook/Notes.marginnotes", "Notebook/Field notes.pdf", "Notebook/files/picture.png",
                     "Other/attachment.bin"] {
          XCTAssertEqual(try Data(contentsOf: folder.appending(path: path)), try Data(contentsOf: check.appending(path: path)))
        }
      }
    }
  }

  @MainActor func testBackupDirectoryRejectsLinksAndUnrelatedFolders() async throws {
    let fm = FileManager.default
    let input = try sampleMarginNote(in: library.root)
    for name in ["Other.marginpkg", "Unsafe.marginbackupall"] {
      let folder = library.root.appending(path: name, directoryHint: .isDirectory)
      try fm.createDirectory(at: folder, withIntermediateDirectories: false)
      _ = try Library.unpack(input, into: folder)
      if name == "Unsafe.marginbackupall" {
        try fm.createSymbolicLink(at: folder.appending(path: "Notebook/link"), withDestinationURL: input)
      }
      let next = Library(id: UUID())
      defer { try? fm.removeItem(at: next.root) }
      do { _ = try await next.importMarginNote(folder); XCTFail("Expected to reject " + name) } catch {}
      XCTAssertFalse(fm.fileExists(atPath: next.root.path))
      XCTAssertTrue(fm.fileExists(atPath: input.path))
    }
  }

  private func exportedBytes(_ selection: PackageSelection, library: Library, db: Database) throws -> Data {
    let file = try library.exportPackage(selection, db: db)
    defer { try? FileManager.default.removeItem(at: file.url.deletingLastPathComponent()) }
    return try Data(contentsOf: file.url)
  }

  @MainActor func testOriginalImportsTravelOnlyWhenSelected() async throws {
    let input = try sampleMarginNote(in: library.root, extraPath: "Unknown/attachment.bin")
    let original = try Data(contentsOf: input)
    let source = Library(stagingIn: library.root)
    let (db, _) = try await source.importMarginNote(input)
    let book = try XCTUnwrap(db.allDocuments().first)
    let topic = try XCTUnwrap(db.allTopics().first)
    var card = try XCTUnwrap(db.cardsForTopic(id: topic.id).first { $0.title == "Archive card" })
    let key = try XCTUnwrap(card.highlightPicHash)
    let image = try Data(contentsOf: XCTUnwrap(source.imageURL(key)))
    let fm = FileManager.default
    // A later import can have the same filename and a different payload.
    let later = source.originals.appending(path: "2026-10-01T00:00:00.000Z_" + UUID().uuidString)
    try fm.createDirectory(at: later, withIntermediateDirectories: false)
    let other = try Data(contentsOf: sampleMarginNote(in: library.root, extraPath: "Other/attachment.bin"))
    try other.write(to: later.appending(path: input.lastPathComponent))
    let (ordinary, _) = try source.exportFolder(db: db, into: library.root)
    XCTAssertFalse(fm.fileExists(atPath: ordinary.appending(path: "Original").path))
    XCTAssertFalse(fm.fileExists(atPath: ordinary.appending(path: "Originals.json").path))
    let plain = Library(stagingIn: library.root)
    _ = try plain.importFolder(ordinary)
    XCTAssertTrue(plain.originalPackages.isEmpty)

    let (folder, missing) = try source.exportFolder(db: db, into: library.root, includeOriginals: true)
    XCTAssertEqual(missing, 0)
    try fm.removeItem(at: folder.appending(path: "Media/" + key))
    try Data([1]).write(to: folder.appending(path: "Original/unlisted.zip"))
    let destination = Library(stagingIn: library.root)
    let (restored, unavailable) = try destination.importFolder(folder)
    XCTAssertEqual(unavailable, 0)
    XCTAssertEqual(try Data(contentsOf: XCTUnwrap(destination.imageURL(key))), image)
    XCTAssertEqual(destination.originalPackages.count, 2)
    XCTAssertEqual(try Data(contentsOf: destination.originals.appending(path: input.lastPathComponent)), original)
    XCTAssertEqual(try Data(contentsOf: destination.originals.appending(path: later.lastPathComponent)
      .appending(path: input.lastPathComponent)), other)
    XCTAssertEqual(try exportedBytes(.document(book.id), library: destination, db: restored), original)
    card.notesText = "Keep this edit"
    try restored.updateCard(card)
    let (again, _) = try destination.exportFolder(db: restored, into: library.root, includeOriginals: true)
    let edited = Library(stagingIn: library.root)
    let (final, _) = try edited.importFolder(again)
    XCTAssertEqual(try final.getCard(id: card.id)?.notesText, card.notesText)
    XCTAssertNotEqual(try exportedBytes(.document(book.id), library: edited, db: final), original)
    XCTAssertEqual(try Data(contentsOf: edited.originals.appending(path: input.lastPathComponent)), original)
  }

  func testOriginalImportsThroughAliasedLibraryRoot() throws {
    let fm = FileManager.default
    let storage = library.root.appending(path: "Private/Storage")
    try fm.createDirectory(at: storage, withIntermediateDirectories: true)
    // Model /var and /private/var. Foundation can enumerate children
    // under the resolved prefix even when the library URL uses the alias.
    let alias = library.root.appending(path: "Storage")
    try fm.createSymbolicLink(at: alias, withDestinationURL: storage)
    let source = Library(stagingIn: alias)
    let nested = source.originals.appending(path: "Later")
    try fm.createDirectory(at: nested, withIntermediateDirectories: true)
    let name = "Notes #1.marginnotes"
    try Data([1]).write(to: source.originals.appending(path: name))
    try Data([2]).write(to: nested.appending(path: name))
    let db = try Database(inMemory: true)
    let (folder, _) = try source.exportFolder(db: db, into: library.root, includeOriginals: true)
    struct Entry: Decodable { let path: [String] }
    let entries = try JSONDecoder().decode([Entry].self, from: Data(contentsOf: folder.appending(path: "Originals.json")))
    XCTAssertEqual(entries.map(\.path), [["Later", name], [name]])
    let copy = Library(stagingIn: library.root)
    _ = try copy.importFolder(folder)
    XCTAssertEqual(try Data(contentsOf: copy.originals.appending(path: name)), Data([1]))
    XCTAssertEqual(try Data(contentsOf: copy.originals.appending(path: "Later/" + name)), Data([2]))
  }

  func testOriginalImportRejectsCorruptionAndLinks() throws {
    let db = try Database(inMemory: true)
    let fm = FileManager.default
    try fm.createDirectory(at: library.originals, withIntermediateDirectories: true)
    let file = library.originals.appending(path: "Notes #1.marginnotes")
    try Data([1, 2]).write(to: file)
    let (folder, _) = try library.exportFolder(db: db, into: library.root, includeOriginals: true)
    let archive = folder.appending(path: "Original/Notes #1.marginnotes")
    let destination = Library(stagingIn: library.root)
    func reject() {
      XCTAssertThrowsError(try destination.importFolder(folder))
      XCTAssertFalse(fm.fileExists(atPath: destination.root.path))
    }
    try Data([3, 4]).write(to: archive)
    reject()
    try fm.removeItem(at: archive)
    reject()
    try fm.createSymbolicLink(at: archive, withDestinationURL: file)
    reject()
    let index = folder.appending(path: "Originals.json")
    let digest = SHA256.hash(data: Data([1, 2])).map { String(format: "%02x", $0) }.joined()
    for path in [["..", "Notes #1.marginnotes"], ["file/name"], ["/tmp"], ["a", "b", "c"]] {
      try JSONSerialization.data(withJSONObject: [["path": path, "sha256": digest]]).write(to: index)
      reject()
    }
    XCTAssertEqual(try Data(contentsOf: file), Data([1, 2]))
  }

  @MainActor func testExactPackageSurvivesReopenAndReadingButNotEdits() async throws {
    let input = try sampleMarginNote(in: library.root, extraPath: "Unknown/field.bin")
    let original = try Data(contentsOf: input)
    let target = Library(id: UUID())
    defer { try? FileManager.default.removeItem(at: target.root) }
    _ = try await target.importMarginNote(input)
    let db = try target.open()
    let book = try XCTUnwrap(db.allDocuments().first)
    let topic = try XCTUnwrap(db.allTopics().first)
    let cards = try db.cardsForTopic(id: topic.id)
    let card = try XCTUnwrap(cards.first { $0.title == "Archive card" })
    func exported() throws -> Data { try exportedBytes(.document(book.id), library: target, db: db) }
    XCTAssertEqual(try exported(), original)
    try db.updateDocumentLastVisited(id: book.id)
    try db.updateTopicMindMapPosition(id: topic.id, panX: 91, panY: 23, zoomScale: 1.3)
    try db.updateTopicLastDocument(id: topic.id, md5: book.md5)
    XCTAssertEqual(try exported(), original)
    XCTAssertNotEqual(try exportedBytes(.notebook(topic.id), library: target, db: db), original)
    if let folder = book.folderId {
      XCTAssertNotEqual(try exportedBytes(.folder(folder), library: target, db: db), original)
    }
    let link = CardLink(topicId: topic.id, sourceCardId: card.id,
                        targetCardId: try XCTUnwrap(cards.first { $0.id != card.id }).id, label: "Local")
    try db.insertLink(link)
    XCTAssertNotEqual(try exported(), original)
    try db.deleteLink(id: link.id)
    XCTAssertEqual(try exported(), original)
    var edited = card
    edited.notesText = "Keep this local edit"
    try db.updateCard(edited)
    let changed = try target.exportPackage(.document(book.id), db: db)
    defer { try? FileManager.default.removeItem(at: changed.url.deletingLastPathComponent()) }
    XCTAssertNotEqual(try Data(contentsOf: changed.url), original)
    let copy = Library(id: UUID())
    defer { try? FileManager.default.removeItem(at: copy.root) }
    let (reopened, _) = try await copy.importMarginNote(changed.url)
    XCTAssertEqual(try reopened.getCard(id: card.id)?.notesText, edited.notesText)
    XCTAssertEqual(try Data(contentsOf: XCTUnwrap(target.originalPackage)), original)
  }

  @MainActor func testExactPackageVerifiesArchiveSourceAndExportOptions() async throws {
    let db = try Database(inMemory: true)
    let input = try sampleMarginNote(in: library.root, extraPath: "unknown.native")
    let original = try Data(contentsOf: input)
    _ = try await PendingMarginNote(input, into: library, db: db).apply(db: db, choices: [:])
    let book = try XCTUnwrap(db.allDocuments().first)
    let archive = try XCTUnwrap(library.originalPackage)
    let source = library.source(book)
    let pdf = try Data(contentsOf: source)
    func exported() throws -> Data { try exportedBytes(.document(book.id), library: library, db: db) }
    XCTAssertEqual(try exported(), original)
    let setting = PDFPageNumberPreferences.key(for: book.md5)
    let old = UserDefaults.standard.object(forKey: setting)
    defer { UserDefaults.standard.set(old, forKey: setting) }
    UserDefaults.standard.set(true, forKey: setting)
    XCTAssertNotEqual(try exported(), original)
    UserDefaults.standard.set(false, forKey: setting)
    try (pdf + Data("\n%changed".utf8)).write(to: source, options: .atomic)
    XCTAssertNotEqual(try exported(), original)
    try pdf.write(to: source, options: .atomic)
    XCTAssertEqual(try exported(), original)
    let other = try Data(contentsOf: sampleMarginNote(in: library.root, extraPath: "other.native"))
    try other.write(to: archive, options: .atomic)
    let rebuilt = try exported()
    XCTAssertNotEqual(rebuilt, other)
    XCTAssertNotEqual(rebuilt, original)
    try FileManager.default.removeItem(at: archive)
    XCTAssertNotEqual(try exported(), original)
  }

  @MainActor func testExactPackageRejectsMergeAndAdditionalNotebook() async throws {
    let db = try Database(inMemory: true)
    let input = try sampleMarginNote(in: library.root)
    let original = try Data(contentsOf: input)
    let existing = Topic(title: "Archive notebook")
    try db.insertTopic(existing)
    let merge = try await PendingMarginNote(input, into: library, db: db)
    let id = try XCTUnwrap(merge.matches.first?.id)
    _ = try merge.apply(db: db, choices: [id: .merge])
    let book = try XCTUnwrap(db.allDocuments().first)
    func exported() throws -> Data { try exportedBytes(.document(book.id), library: library, db: db) }
    XCTAssertNotEqual(try exported(), original)
    let replace = try await PendingMarginNote(input, into: library, db: db)
    _ = try replace.apply(db: db, choices: [id: .replace])
    XCTAssertEqual(try exported(), original)
    let extra = Topic(title: "More notes")
    try db.insertTopic(extra)
    try db.insertCard(NoteCard(topicId: extra.id, bookMD5: book.md5 + "-other", title: "Different book"))
    XCTAssertEqual(try exported(), original)
    try db.insertCard(NoteCard(topicId: extra.id, bookMD5: book.md5, title: "Another notebook"))
    XCTAssertNotEqual(try exported(), original)
  }

  @MainActor func testExactPackageStreamsMacSnapshotAndRejectsStaleState() async throws {
    let input = try sampleMarginNote(in: library.root, extraPath: "Unknown/preserved")
    let original = try Data(contentsOf: input)
    let target = Library(id: UUID())
    defer { try? FileManager.default.removeItem(at: target.root) }
    let (db, _) = try await target.importMarginNote(input)
    let book = try XCTUnwrap(db.allDocuments().first)
    let topic = try XCTUnwrap(db.allTopics().first)
    let snapshot = try ImportedPackageStore.snapshot(document: book, topicIDs: [topic.id], database: db,
      fileHash: ImportedPackageStore.fileHash(target.source(book)))
    func hex(_ data: Data) -> String { data.map { String(format: "%02x", $0) }.joined() }
    try db.execute("""
      DROP TABLE mobile_package_exports;
      INSERT INTO imported_packages VALUES('book','["\(topic.id)"]',X'\(hex(snapshot))',X'\(hex(original))');
      """)
    try FileManager.default.removeItem(at: target.originals)
    func exported() throws -> Data { try exportedBytes(.document(book.id), library: target, db: db) }
    XCTAssertEqual(try exported(), original)
    try db.execute("UPDATE imported_packages SET archive = X'010203'")
    XCTAssertNotEqual(try exported(), original)
    var otherPDF = try Data(contentsOf: target.source(book))
    otherPDF[otherPDF.count - 1] ^= 1
    let otherURL = library.root.appending(path: "Different.pdf")
    try otherPDF.write(to: otherURL)
    let different = try Data(contentsOf: sampleMarginNote(in: library.root, document: otherURL))
    try db.execute("UPDATE imported_packages SET archive = X'\(hex(different))'")
    XCTAssertNotEqual(try exported(), different)
    try db.execute("UPDATE imported_packages SET archive = X'\(hex(original))'")
    XCTAssertEqual(try exported(), original)
    try db.renameDocument(id: book.id, newTitle: "Renamed book")
    XCTAssertNotEqual(try exported(), original)
  }

  @MainActor func testNativePackageRejectsTraversalAndAmbiguousDatabases() async throws {
    for path in ["../escape", "/absolute", "duplicate.sqlite", "Notebook/Field notes.pdf"] {
      let input = try sampleMarginNote(in: library.root, extraPath: path)
      let next = Library(id: UUID())
      do { _ = try await next.importMarginNote(input); XCTFail("Expected package import to fail") } catch {}
      XCTAssertFalse(FileManager.default.fileExists(atPath: next.root.path))
    }
  }

  @MainActor func testNativePackageRejectsCorruptDocument() async throws {
    let package = try sampleMarginNote(in: library.root)
    var bytes = try Data(contentsOf: package)
    let pdf = try XCTUnwrap(bytes.range(of: Data("%PDF-".utf8)))
    bytes[pdf.lowerBound] ^= 1
    try bytes.write(to: package)
    let next = Library(id: UUID())
    do { _ = try await next.importMarginNote(package); XCTFail("Expected package import to fail") } catch {}
    XCTAssertFalse(FileManager.default.fileExists(atPath: next.root.path))
  }

  @MainActor func testNativeNotesIgnoreExternalPathsAndKeepRelinkableBook() async throws {
    let package = try sampleMarginNote(in: library.root)
    let notes = package.deletingLastPathComponent().appending(path: "Notes.marginnotes")
    let next = Library(id: UUID())
    defer { try? FileManager.default.removeItem(at: next.root) }
    let (db, missing) = try await next.importMarginNote(notes)
    XCTAssertEqual(missing, 2)
    let book = try XCTUnwrap(db.allDocuments().first)
    XCTAssertFalse(FileManager.default.fileExists(atPath: next.source(book).path))
    XCTAssertEqual(book.filePath, book.originalPDFName)
    XCTAssertEqual(try db.allTopics().first?.bookMD5List, ["book"])
  }
}

extension StudyTests {
  @MainActor func testEditedPackage() async throws {
    let input = try sampleMarginNote(in: library.root)
    let source = Library(id: UUID()), copy = Library(id: UUID())
    defer {
      for item in [source, copy] { try? FileManager.default.removeItem(at: item.root) }
    }
    let (db, _) = try await source.importMarginNote(input)
    let topic = try XCTUnwrap(db.allTopics().first)
    let book = try XCTUnwrap(db.allDocuments().first)
    var card = try XCTUnwrap(db.cardsForTopic(id: topic.id).first { $0.title == "Archive card" })
    card.title = "Edited"
    card.notesText = "Before\nBold\nAfter\n#study"
    card.tags = ["study", "later"]
    card.richComments = [RichNoteComment(text: "Bold", rtf: Data("{\\rtf1\\b Bold}".utf8))]
    card.isFolded = true
    try db.updateCard(card)
    let file = try source.exportPackage(.notebook(topic.id), db: db)
    defer { try? FileManager.default.removeItem(at: file.url.deletingLastPathComponent()) }
    let (restored, missing) = try await copy.importMarginNote(file.url)
    XCTAssertEqual(missing, 0)
    let cards = try restored.cardsForTopic(id: topic.id)
    XCTAssertEqual(cards.count, 2)
    let edited = try XCTUnwrap(cards.first { $0.id == card.id })
    XCTAssertEqual(edited.title, card.title)
    XCTAssertEqual(edited.richComments, card.richComments)
    XCTAssertEqual(edited.notesText, card.notesText + "\n#later")
    XCTAssertEqual(edited.tags, card.tags)
    XCTAssertTrue(edited.isFolded)
    XCTAssertEqual(cards.first { $0.title == "Linked card" }?.groupNoteId, edited.id)
    XCTAssertNotNil(copy.imageURL(try XCTUnwrap(edited.highlightPicHash)))
    XCTAssertEqual(try Data(contentsOf: XCTUnwrap(source.originalPackage)), try Data(contentsOf: input))
    let picture = try XCTUnwrap(source.imageURL(XCTUnwrap(card.highlightPicHash)))
    let expected = try Data(contentsOf: picture)
    try FileManager.default.removeItem(at: picture)
    let repaired = try source.exportPackage(.document(book.id), db: db)
    defer { try? FileManager.default.removeItem(at: repaired.url.deletingLastPathComponent()) }
    XCTAssertEqual(try Data(contentsOf: picture), expected)
    XCTAssertEqual(try db.getCard(id: card.id)?.notesText, card.notesText)
    try FileManager.default.removeItem(at: picture)
    try FileManager.default.removeItem(at: XCTUnwrap(source.originalPackage))
    XCTAssertThrowsError(try source.exportPackage(.document(book.id), db: db))
    try expected.write(to: picture)
    try FileManager.default.removeItem(at: source.source(book))
    XCTAssertThrowsError(try source.exportPackage(.document(book.id), db: db))
  }

  @MainActor func testNativeOriginalVerifiesReencodedImageAndPreservesEdits() async throws {
    let db = try Database(inMemory: true)
    var card = try await sampleNativeRecovery(in: library, db: db)
    let key = try XCTUnwrap(card.highlightPicHash)
    let original = try XCTUnwrap(library.originalPackage)
    let untouched = try Data(contentsOf: original)
    let alternate = try sampleMarginNote(in: library.root)
    // Same source note, book and filename, different picture.
    try Data(contentsOf: alternate).write(to: original)
    let resolver = CardImageRecovery.shared
    let wrong = await resolver.resolve(key, in: card.topicId, library: library, db: db)
    XCTAssertNil(wrong)
    try untouched.write(to: original)
    let replacement = String(repeating: "a", count: 64) + ".png"
    card.highlightPicHash = replacement
    try db.updateCard(card)
    let replaced = await resolver.resolve(replacement, in: card.topicId, library: library, db: db)
    XCTAssertNil(replaced)
    XCTAssertNil(library.imageURL(key))
    card.highlightPicHash = key
    card.notesText = "Locally edited"
    try db.updateCard(card)
    let damaged = library.originals.appending(path: "zzz.marginpkg")
    try Data([1, 2, 3]).write(to: damaged)
    let recovered = await resolver.resolve(key, in: card.topicId, library: library, db: db)
    let png = try Data(contentsOf: XCTUnwrap(recovered))
    XCTAssertEqual(SHA256.hash(data: png).map { String(format: "%02x", $0) }.joined() + ".png", key)
    XCTAssertEqual(try Data(contentsOf: original), untouched)
    XCTAssertEqual(try db.getCard(id: card.id)?.notesText, "Locally edited")
  }

  @MainActor func testNativeOriginalRequiresMatchingNoteAndLocalPackage() async throws {
    let db = try Database(inMemory: true)
    let card = try await sampleNativeRecovery(in: library, db: db)
    let key = try XCTUnwrap(card.highlightPicHash)
    let unrelated = NoteCard(topicId: card.topicId, title: card.title, highlightPicHash: key)
    try library.recoverImages(for: [unrelated], db: db)
    XCTAssertNil(library.imageURL(key))
    let original = try XCTUnwrap(library.originalPackage)
    let moved = library.root.appending(path: "Other.marginpkg")
    try FileManager.default.moveItem(at: original, to: moved)
    try FileManager.default.createSymbolicLink(at: original, withDestinationURL: moved)
    try library.recoverImages(for: [card], db: db)
    XCTAssertNil(library.imageURL(key))
    try FileManager.default.removeItem(at: original)
    try FileManager.default.moveItem(at: moved, to: original)
    try library.recoverImages(for: [card], db: db)
    XCTAssertNotNil(library.imageURL(key))
  }

  @MainActor func testNativeStandaloneWrappedJPEGAndPaintInFolderTransfer() async throws {
    let db = try Database(inMemory: true)
    let jpeg = try XCTUnwrap(UIImage(data: sampleChart())?.jpegData(compressionQuality: 0.85))
    let wrapper = try PropertyListSerialization.data(fromPropertyList: ["$objects": ["$null", jpeg]], format: .binary, options: 0)
    let hex = wrapper.map { String(format: "%02x", $0) }.joined()
    try db.execute("""
      CREATE TABLE ZBOOKNOTE(ZUUID,ZNOTETITLE,ZPIC);
      INSERT INTO ZBOOKNOTE VALUES('non-uuid','Photo','paint:scan');
      CREATE TABLE ZMEDIA(ZMD5 TEXT,ZDATA BLOB);
      INSERT INTO ZMEDIA VALUES('scan',X'\(hex)');
      """)
    let input = library.root.appending(path: "Notes #1.marginnotes")
    try db.writeSnapshot(to: input)
    let copy = Library(id: UUID())
    defer { try? FileManager.default.removeItem(at: copy.root) }
    let (active, _) = try await copy.importMarginNote(input)
    let topic = try XCTUnwrap(active.allTopics().first)
    let card = try XCTUnwrap(active.cardsForTopic(id: topic.id).first)
    let key = try XCTUnwrap(card.highlightPicHash)
    let file = try XCTUnwrap(copy.imageURL(key))
    let expected = try Data(contentsOf: file)
    XCTAssertNotEqual(expected, jpeg)
    try FileManager.default.removeItem(at: file)
    let (folder, missing) = try copy.exportFolder(db: active, into: library.root)
    XCTAssertEqual(missing, 0)
    XCTAssertEqual(try Data(contentsOf: folder.appending(path: "Media/" + key)), expected)
    XCTAssertNil(copy.imageURL(key))
    XCTAssertEqual(try Data(contentsOf: XCTUnwrap(copy.originalPackage)), try Data(contentsOf: input))
    XCTAssertEqual(copy.originalPackages.count, 1)
  }

  func testSearchSelectionLeavesRoomForLayerToolbarAndDock() {
    XCTAssertGreaterThan(MapCornerLayout.searchHeight, 86)
    XCTAssertLessThan(MapCornerLayout.searchHeight, 240)
    XCTAssertEqual(MapCornerLayout.searchAlignment(height: 660, cardHeight: 142), .center)
    XCTAssertEqual(MapCornerLayout.searchAlignment(height: 240, cardHeight: 440), .center)
    let pane = CGSize(width: 320, height: 240)
    let anchor = MapCornerLayout.searchAlignment(height: pane.height, cardHeight: 80)
    let card = CGRect(x: 80, y: pane.height * anchor.y - 40, width: 160, height: 80)
    let bar = MapCardToolbar.origin(card: card, pane: pane, top: MapCornerLayout.toolbarTop)
    XCTAssertGreaterThanOrEqual(bar.y, MapCornerLayout.layerInset + MapCornerLayout.target)
    XCTAssertLessThanOrEqual(bar.y + MapCardToolbar.height, card.minY)
    XCTAssertLessThanOrEqual(card.maxY, pane.height - MapCornerLayout.zoomInset - MapCornerLayout.target)
  }

  func testSearchLayoutWrapsOnlyWhenControlsNeedTheSpace() {
    XCTAssertEqual(SearchBarLayout.target, 44)
    XCTAssertFalse(SearchBarLayout.wraps(width: 280, scope: 72, navigation: 0))
    XCTAssertFalse(SearchBarLayout.wraps(width: 320, scope: 72, navigation: 65))
    XCTAssertTrue(SearchBarLayout.wraps(width: 320, scope: 44, navigation: 163))
    XCTAssertFalse(SearchBarLayout.wraps(width: 372, scope: 44, navigation: 163))
    XCTAssertTrue(SearchBarLayout.wraps(width: 372, scope: 72, navigation: 179))
    XCTAssertFalse(SearchBarLayout.wraps(width: 420, scope: 72, navigation: 179))
  }

  @MainActor func testHostedMindMapSearchKeepsItsFieldWhenResized() {
    let search = MapSearch()
    search.presented = true
    search.input = "review"
    search.query = search.input
    let topic = UUID()
    let matches = ["Review plan", "Review prompt", "Review later"].map { NoteCard(topicId: topic, title: $0) }
    search.choose(matches[1].id)
    let host = UIHostingController(rootView: MapSearchBar(search: search, matches: matches))
    for (width, height): (CGFloat, CGFloat) in [(566, 44), (320, 88), (367, 44), (720, 44)] {
      let size = host.sizeThatFits(in: CGSize(width: width, height: 200))
      XCTAssertEqual(size.height, height, accuracy: 1, "Pane width \(width)")
      XCTAssertEqual(search.input, "review")
      XCTAssertEqual(search.current, matches[1].id)
    }
  }

  func testMapSearchScopesAndTemporaryFolds() throws {
    let topic = UUID()
    var root = NoteCard(topicId: topic, title: "Recall")
    root.isFolded = true
    var child = NoteCard(topicId: topic, highlightText: "Practice")
    child.groupNoteId = root.id
    child.isFolded = true
    var leaf = NoteCard(topicId: topic, title: "Details", notesText: "Active recall")
    leaf.groupNoteId = child.id
    leaf.tags = ["Memory"]
    leaf.excerptSegments = [ExcerptSegment(text: "Second passage")]
    var other = NoteCard(topicId: topic, title: "Other")
    other.isFolded = true
    var hidden = NoteCard(topicId: topic, title: "Unrelated")
    hidden.groupNoteId = other.id
    let cards = [root, child, leaf, other, hidden]
    let search = MapSearch()
    search.presented = true
    search.query = "RECALL"
    let both = search.matches(in: cards)
    XCTAssertEqual(both.map(\.id), [root.id, leaf.id])
    search.choose(root.id)
    search.step(-1, in: both)
    XCTAssertEqual(search.current, leaf.id)
    search.step(1, in: both)
    XCTAssertEqual(search.current, root.id)
    search.scope = .title
    XCTAssertEqual(search.matches(in: cards), [root])
    search.query = "practice"
    XCTAssertEqual(search.matches(in: cards), [child])
    search.scope = .content
    for term in ["recall", "memory", "passage"] {
      search.query = term
      XCTAssertEqual(search.matches(in: cards), [leaf])
    }
    let rows = Branch.rows(cards, expanded: false, revealing: [leaf.id])
    XCTAssertEqual(Set(rows.map(\.id)), [root.id, child.id, leaf.id, other.id])
    XCTAssertNotNil(MobileMapLayout(rows.map(\.card), freeform: false).tree.frames[leaf.id])
    search.close()
    XCTAssertTrue(search.matches(in: cards).isEmpty)
    XCTAssertNil(search.current)
    XCTAssertEqual(Set(Branch.rows(cards, expanded: false).map(\.id)), [root.id, other.id])
  }

  private func existingImageLibrary() throws -> (Database, NoteCard, String) {
    try Library.copyFile(sampleLegacySnapshot(in: library), to: library.database)
    let db = try library.open()
    let topic = try XCTUnwrap(db.allTopics().first)
    let card = try XCTUnwrap(db.notebookGraph(id: topic.id).cards.first)
    let key = try XCTUnwrap(card.highlightPicHash)
    XCTAssertNil(library.imageURL(key))
    return (db, card, key)
  }

  func testExistingLibraryReadSnapshotAllowsConcurrentEdits() throws {
    let (db, card, _) = try existingImageLibrary()
    var edited = card
    edited.title = "We learn from new evidence"
    try db.withReadSnapshot { reader in
      XCTAssertFalse(reader === db)
      XCTAssertEqual(try reader.getCard(id: card.id), card)
      XCTAssertThrowsError(try reader.updateCard(edited))
      try db.updateCard(edited)
      XCTAssertEqual(try reader.getCard(id: card.id), card)
    }
    XCTAssertEqual(try db.getCard(id: card.id)?.title, edited.title)
  }

  func testExistingLibraryRecoversOnceAndKeepsNewerImages() async throws {
    let (db, card, key) = try existingImageLibrary()
    let other = Topic(title: "Another notebook")
    try db.insertTopic(other)
    let unrelated = NoteCard(topicId: other.id, title: "Unrelated", highlightPicHash: "other")
    try db.insertCard(unrelated)
    let bytes = try XCTUnwrap(UIImage(systemName: "book")?.pngData())
    let hex = bytes.map { String(format: "%02x", $0) }.joined()
    try db.execute("CREATE TABLE ZMEDIA(ZMD5 TEXT,ZDATA BLOB); INSERT INTO ZMEDIA VALUES ('other',X'\(hex)'),('same',X'\(hex)')")
    try db.insertCard(NoteCard(topicId: card.topicId, title: "Same notebook", highlightPicHash: "same"))
    let library = self.library
    let results = await withTaskGroup(of: URL?.self) { group in
      for _ in 0..<8 {
        group.addTask { await CardImageRecovery.shared.resolve(key, in: card.topicId, library: library, db: db) }
      }
      var urls: [URL] = []
      for await result in group { if let result { urls.append(result) } }
      return urls
    }
    XCTAssertEqual(results.count, 8)
    XCTAssertEqual(Set(results).count, 1)
    let url = try XCTUnwrap(results.first)
    let recovered = try Data(contentsOf: url)
    XCTAssertEqual(SHA256.hash(data: recovered).map { String(format: "%02x", $0) }.joined() + ".png", key)
    XCTAssertEqual(try Data(contentsOf: XCTUnwrap(library.imageURL("same"))), bytes)
    XCTAssertNil(library.imageURL("other"))
    XCTAssertEqual(try db.getCard(id: card.id), card)
    XCTAssertEqual(try FileManager.default.contentsOfDirectory(atPath: library.media.path).sorted(), [key, "same"].sorted())
    try bytes.write(to: url, options: .atomic)
    try db.execute("UPDATE imported_packages SET archive = X'00'")
    let reopened = try library.open()
    let file = await CardImageRecovery.shared.resolve(key, in: card.topicId, library: library, db: reopened)
    XCTAssertEqual(try Data(contentsOf: XCTUnwrap(file)), bytes)
  }

  func testExistingLibraryImageFailureRetriesAndStaysInItsLibrary() async throws {
    let (db, card, key) = try existingImageLibrary()
    let other = Library(id: UUID())
    let resolver = CardImageRecovery.shared
    let foreign = await resolver.resolve(key, in: card.topicId, library: other, db: db)
    XCTAssertNil(foreign)
    XCTAssertFalse(FileManager.default.fileExists(atPath: other.root.path))
    try db.execute("CREATE TEMP TABLE saved AS SELECT archive FROM imported_packages; UPDATE imported_packages SET archive = X'01'")
    let failed = await resolver.resolve(key, in: card.topicId, library: library, db: db)
    XCTAssertNil(failed)
    try db.execute("UPDATE imported_packages SET archive = (SELECT archive FROM saved)")
    let retried = await resolver.resolve(key, in: card.topicId, library: library, db: db)
    XCTAssertNotNil(retried)
    XCTAssertEqual(try db.getCard(id: card.id), card)
  }

  func testExistingLibraryExportAndMoveBeforeOpeningAnyPreviews() throws {
    let (db, card, key) = try existingImageLibrary()
    let package = try library.exportPackage(.notebook(card.topicId), db: db)
    defer { try? FileManager.default.removeItem(at: package.url.deletingLastPathComponent()) }
    let url = try XCTUnwrap(library.imageURL(key))
    let original = try Data(contentsOf: url)
    try FileManager.default.removeItem(at: url)
    let book = Document(title: "Recording", filePath: "Recording.m4a", md5: "book", totalPages: 0, documentType: "audio")
    try db.insertDocument(book)
    try Data("recording".utf8).write(to: library.source(book))
    var notebook = try XCTUnwrap(db.getTopic(id: card.topicId))
    notebook.bookMD5List = [book.md5]
    try db.updateTopic(notebook)
    var linked = card
    linked.bookMD5 = book.md5
    try db.updateCard(linked)
    let destination = Library(id: UUID())
    defer { try? FileManager.default.removeItem(at: destination.root) }
    let target = try destination.open()
    XCTAssertTrue(try library.move([book], db: db, to: destination, target: target).isEmpty)
    XCTAssertEqual(try Data(contentsOf: XCTUnwrap(destination.imageURL(key))), original)
    XCTAssertEqual(try target.getCard(id: card.id)?.highlightPicHash, key)
  }

  func testExistingWrapperRendersWithoutReplacingOriginal() throws {
    let png = try XCTUnwrap(UIImage(systemName: "book")?.pngData())
    let wrapper = try PropertyListSerialization.data(fromPropertyList: ["$objects": ["$null", png]], format: .binary, options: 0)
    let key = try library.saveImage(wrapper)
    let url = try XCTUnwrap(library.imageURL(key))
    XCTAssertGreaterThan(try ExcerptImage.saved(url).pixels(limit: 120).width, 0)
    XCTAssertEqual(MediaStorage(library: library).loadImage(hash: key), png)
    XCTAssertEqual(try Data(contentsOf: url), wrapper)
  }

  @MainActor func testWindowExistingCardRestoresVisibleImage() async throws {
    let (db, card, key) = try existingImageLibrary()
    try await checkRestoredCard(db, card, key, name: "Recovered notebook card")
  }

  @MainActor func testWindowNativeOriginalRestoresVisibleImage() async throws {
    let db = try Database(inMemory: true)
    let card = try await sampleNativeRecovery(in: library, db: db)
    try await checkRestoredCard(db, card, XCTUnwrap(card.highlightPicHash), name: "Recovered native card")
  }

  @MainActor private func checkRestoredCard(_ db: Database, _ card: NoteCard, _ key: String, name: String) async throws {
    let scene = try XCTUnwrap(UIApplication.shared.connectedScenes.compactMap { $0 as? UIWindowScene }.first)
    let previous = scene.keyWindow
    let window = UIWindow(windowScene: scene)
    defer { window.isHidden = true; previous?.makeKey() }
    let store = Store(bibliographies: Bibliographies(defaults: nil))
    store.library = library
    store.db = db
    let view = MapCardLabel(card: card).frame(width: 260).background(Color.white)
      .frame(maxWidth: .infinity, maxHeight: .infinity).background(Color.gray.opacity(0.1)).environmentObject(store)
    window.rootViewController = UIHostingController(rootView: view)
    window.makeKeyAndVisible()
    let box = CGRect(x: window.bounds.midX - 140, y: window.bounds.midY - 160, width: 280, height: 320)
    let format = UIGraphicsImageRendererFormat()
    format.scale = 1
    let renderer = UIGraphicsImageRenderer(size: box.size, format: format)
    let rgb = try XCTUnwrap(CGContext(data: nil, width: 280, height: 320, bitsPerComponent: 8, bytesPerRow: 1120,
      space: CGColorSpaceCreateDeviceRGB(), bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue))
    func capture() throws -> (UIImage, Set<Int>) {
      let image = renderer.image { _ in window.drawHierarchy(in: window.bounds.offsetBy(dx: -box.minX, dy: -box.minY), afterScreenUpdates: true) }
      rgb.draw(try XCTUnwrap(image.cgImage), in: CGRect(origin: .zero, size: box.size))
      let pixels = try XCTUnwrap(rgb.data).assumingMemoryBound(to: UInt8.self)
      var teal = Set<Int>()
      for offset in stride(from: 0, to: 280 * 320 * 4, by: 4) {
        if pixels[offset] < 100 && pixels[offset + 1] > 140 && pixels[offset + 2] > 165 {
          teal.insert(offset / 4)
        }
      }
      return (image, teal)
    }
    // The system can settle a centered image one pixel higher or lower.
    // Compare the shape in both directions so a shift, lost bar or blank
    // preview fails even if the overall number of teal pixels is similar.
    func matches(_ first: Set<Int>, _ second: Set<Int>) -> Bool {
      first.subtracting(second).allSatisfy { pixel in
        (-1...1).contains { dy in
          (-1...1).contains { dx in
            (0..<280).contains(pixel % 280 + dx) && second.contains(pixel + dy * 280 + dx)
          }
        }
      }
    }
    for _ in 0..<50 {
      try await Task.sleep(for: .milliseconds(100))
      if library.imageURL(key) != nil, try capture().1.count > 8000 { break }
    }
    let (image, initial) = try capture()
    XCTAssertGreaterThan(initial.count, 8000)
    for sample in 1...5 {
      try await Task.sleep(for: .milliseconds(100))
      let (current, mask) = try capture()
      guard matches(initial, mask), matches(mask, initial) else {
        add(XCTAttachment(image: current))
        XCTFail("Recovered image changed at sample \(sample), from \(initial.count) to \(mask.count) teal pixels")
        break
      }
    }
    let shot = XCTAttachment(image: image)
    shot.name = name
    shot.lifetime = .keepAlways
    add(shot)
  }

  func testLegacySnapshotRecovery() throws {
    let snapshot = try sampleLegacySnapshot(in: library)
    let original = try Data(contentsOf: snapshot)
    let db = try library.open(copy: snapshot)
    XCTAssertEqual(try Data(contentsOf: snapshot), original)
    let topic = try XCTUnwrap(db.allTopics().first)
    var card = try XCTUnwrap(db.cardsForTopic(id: topic.id).first)
    let key = try XCTUnwrap(card.highlightPicHash)
    let png = try Data(contentsOf: XCTUnwrap(library.imageURL(key)))
    XCTAssertEqual(SHA256.hash(data: png).map { String(format: "%02x", $0) }.joined() + ".png", key)
    XCTAssertNotNil(UIImage(data: png))
    XCTAssertEqual(Set(card.tags), ["local", "archived"])
    XCTAssertEqual(card.notesText, "Original with local edits\n#archived")
    XCTAssertEqual(card.richComments?.first?.text, "Original")
    let decoded = try FormattedNote.decode(card.notesText, XCTUnwrap(card.richComments))
    let font = try XCTUnwrap(decoded.attribute(.font, at: 0, effectiveRange: nil) as? UIFont)
    XCTAssertTrue(font.fontDescriptor.symbolicTraits.contains(.traitBold))
    XCTAssertEqual(try db.searchCards(query: "archived").map(\.id), [card.id])
    card.tags = []
    card.notesText = "Original with local edits"
    card.richComments = nil
    try db.updateCard(card)
    let reopened = try library.open()
    XCTAssertEqual(try reopened.notebookGraph(id: topic.id).cards, [card])
  }

  func testRetainedImageTransferAfterMetadataRecovery() throws {
    let db = try library.open(copy: sampleLegacySnapshot(in: library))
    let topic = try XCTUnwrap(db.allTopics().first)
    let card = try XCTUnwrap(db.cardsForTopic(id: topic.id).first)
    let key = try XCTUnwrap(card.highlightPicHash)
    let file = try XCTUnwrap(library.imageURL(key))
    let original = try Data(contentsOf: file)
    try FileManager.default.removeItem(at: file)
    let (folder, missing) = try library.exportFolder(db: db, into: library.root)
    XCTAssertEqual(missing, 0)
    XCTAssertNil(library.imageURL(key))
    let packed = folder.appending(path: "Media").appendingPathComponent(key)
    XCTAssertEqual(try Data(contentsOf: packed), original)
    try FileManager.default.removeItem(at: packed)
    let recovered = Library(id: UUID()), newer = Library(id: UUID())
    defer {
      for copy in [recovered, newer] { try? FileManager.default.removeItem(at: copy.root) }
    }
    let (copy, unavailable) = try recovered.importFolder(folder)
    XCTAssertEqual(unavailable, 0)
    XCTAssertEqual(try copy.getCard(id: card.id), card)
    XCTAssertEqual(try Data(contentsOf: XCTUnwrap(recovered.imageURL(key))), original)
    let replacement = try XCTUnwrap(UIImage(systemName: "star")?.pngData())
    try replacement.write(to: packed)
    XCTAssertEqual(try newer.importFolder(folder).1, 0)
    XCTAssertEqual(try Data(contentsOf: XCTUnwrap(newer.imageURL(key))), replacement)
  }

  func testEmbeddedMediaSkipsUnreferencedAndUnsafeImages() throws {
    let db = try Database(inMemory: true)
    let topic = Topic(title: "Imported")
    try db.insertTopic(topic)
    let png = try XCTUnwrap(UIImage(systemName: "book")?.pngData())
    let wrapped = try PropertyListSerialization.data(fromPropertyList: ["$objects": ["$null", png]],
                                                      format: .binary, options: 0)
    let hex = wrapped.map { String(format: "%02x", $0) }.joined()
    try db.execute("""
      CREATE TABLE ZMEDIA(ZMD5 TEXT, ZDATA BLOB);
      INSERT INTO ZMEDIA VALUES ('picture', X'\(hex)'), ('unused', X'\(hex)'), ('../outside', X'\(hex)'),
        ('broken', X'89504e470d0a1a0a'), ('large', zeroblob(100));
      """)
    try FileManager.default.createDirectory(at: library.media, withIntermediateDirectories: true)
    try wrapped.write(to: library.media.appending(path: "wrapper.png"))
    for key in ["picture", "picture", "wrapper", "broken", "../outside", "unavailable"] {
      var card = NoteCard(topicId: topic.id, title: key)
      card.highlightPicHash = key
      try db.insertCard(card)
    }
    let (folder, missing) = try library.exportFolder(db: db, into: library.root)
    XCTAssertEqual(missing, 3)
    let images = folder.appending(path: "Media")
    XCTAssertEqual(try FileManager.default.contentsOfDirectory(atPath: images.path).sorted(), ["picture", "wrapper"])
    XCTAssertEqual(try Data(contentsOf: images.appending(path: "wrapper")), png)
    XCTAssertEqual(try Data(contentsOf: library.media.appending(path: "wrapper.png")), wrapped)
    XCTAssertEqual(try Data(contentsOf: images.appending(path: "picture")), png)
    XCTAssertFalse(FileManager.default.fileExists(atPath: folder.appending(path: "outside").path))
  }

  @MainActor func testRetainedSidecarStaysWithinItsBook() throws {
    let db = try Database(inMemory: true)
    let topic = Topic(title: "Original")
    try db.insertTopic(topic)
    var card = NoteCard(topicId: topic.id, title: "Old scan")
    card.highlightPicHash = "picture"
    card.bookMD5 = "other"
    try db.insertCard(card)
    let package = try sampleMarginNote(in: library.root)
    let hex = try Data(contentsOf: package).map { String(format: "%02x", $0) }.joined()
    try db.execute("INSERT INTO imported_packages VALUES('book', '[\"\(topic.id)\"]', X'', X'\(hex)')")
    XCTAssertEqual(try library.exportFolder(db: db, into: library.root).1, 1)
    card.bookMD5 = "book"
    try db.updateCard(card)
    let (folder, missing) = try library.exportFolder(db: db, into: library.root)
    XCTAssertEqual(missing, 0)
    let image = try Data(contentsOf: folder.appending(path: "Media/picture"))
    XCTAssertNotNil(UIImage(data: image))
    try db.execute("UPDATE imported_packages SET archive=X'00'")
    XCTAssertEqual(try library.exportFolder(db: db, into: library.root).1, 1)
  }

  func testLegacyRecoveryRetriesAndRollsBack() throws {
    let snapshot = try sampleLegacySnapshot(in: library)
    let db = try Database(url: snapshot)
    let topic = try XCTUnwrap(db.allTopics().first)
    let before = try db.cardsForTopic(id: topic.id)
    try db.execute("""
      CREATE TEMP TABLE saved AS SELECT archive FROM imported_packages;
      UPDATE imported_packages SET archive = X'0001';
      """)
    XCTAssertEqual(try db.notebookGraph(id: topic.id).cards, before)
    try db.execute("""
      UPDATE imported_packages SET archive = (SELECT archive FROM saved);
      CREATE TEMP TRIGGER fail_marker BEFORE INSERT ON imported_tag_comment_recovery
      BEGIN SELECT RAISE(ABORT, 'forced recovery failure'); END;
      """)
    XCTAssertThrowsError(try db.notebookGraph(id: topic.id))
    XCTAssertEqual(try db.cardsForTopic(id: topic.id), before)
    try db.execute("DROP TRIGGER fail_marker")
    let recovered = try XCTUnwrap(db.notebookGraph(id: topic.id).cards.first)
    XCTAssertTrue(recovered.tags.contains("archived"))
    XCTAssertEqual(recovered.richComments?.first?.text, "Original")
  }

  func testNotesOnlyPackage() async throws {
    let db = try Database(inMemory: true)
    let topic = Topic(title: "Ideas")
    try db.insertTopic(topic)
    let card = NoteCard(topicId: topic.id, title: "Standalone", notesText: "Keep me")
    try db.insertCard(card)
    let file = try library.exportPackage(.notebook(topic.id), db: db)
    let copy = Library(id: UUID())
    defer {
      try? FileManager.default.removeItem(at: file.url.deletingLastPathComponent())
      try? FileManager.default.removeItem(at: copy.root)
    }
    let (restored, missing) = try await copy.importMarginNote(file.url)
    XCTAssertEqual(missing, 0)
    XCTAssertTrue(try restored.allDocuments().isEmpty)
    XCTAssertEqual(try restored.cardsForTopic(id: topic.id).map(\.id), [card.id])
  }

  @MainActor func testFolderPackage() async throws {
    let db = try Database(inMemory: true)
    let root = DocumentFolder(name: "..")
    let child = DocumentFolder(parentId: root.id, name: "One/Two")
    try db.insertFolder(root)
    try db.insertFolder(child)
    let pdf = try samplePDF()
    let topic = Topic(title: "Both", bookMD5List: ["a", "b"])
    try db.insertTopic(topic)
    for hash in ["a", "b", "outside"] {
      var book = Document(title: hash, filePath: hash + ".pdf", md5: hash, totalPages: 2)
      book.folderId = hash == "outside" ? nil : child.id
      try db.insertDocument(book)
      let url = hash == "b" ? try annotatedSample(pdf, in: library.root) : pdf
      try FileManager.default.copyItem(at: url, to: library.source(book))
    }
    let parent = NoteCard(topicId: topic.id, title: "Heading")
    try db.insertCard(parent)
    try db.insertCard(NoteCard(topicId: topic.id, bookMD5: "a", title: "Child", groupNoteId: parent.id))
    let file = try library.exportPackage(.folder(root.id), db: db)
    let copy = Library(id: UUID())
    defer {
      try? FileManager.default.removeItem(at: file.url.deletingLastPathComponent())
      try? FileManager.default.removeItem(at: copy.root)
    }
    let (restored, missing) = try await copy.importMarginNote(file.url)
    XCTAssertEqual(missing, 0)
    XCTAssertEqual(Set(try restored.allDocuments().map(\.title)), ["a", "b"])
    XCTAssertTrue(try restored.allFolders().contains { $0.name == "One_Two" })
    XCTAssertEqual(try restored.cardsForTopic(id: topic.id).count, 4)
    XCTAssertNil(try XCTUnwrap(restored.getCard(id: parent.id)).bookMD5)
    let again = try copy.exportPackage(.notebook(topic.id), db: restored)
    let reopened = Library(id: UUID())
    defer {
      try? FileManager.default.removeItem(at: again.url.deletingLastPathComponent())
      try? FileManager.default.removeItem(at: reopened.root)
    }
    let (twice, _) = try await reopened.importMarginNote(again.url)
    XCTAssertEqual(try twice.cardsForTopic(id: topic.id).count, 4)
  }
}

extension StudyTests {
  @MainActor func testMergeAndReplaceNativeNotebook() async throws {
    let input = try sampleMarginNote(in: library.root)
    let db = try Database(inMemory: true)
    let existing = Topic(title: "  ARCHIVE notebook ")
    let unrelated = Topic(title: "Keep")
    for topic in [existing, unrelated] { try db.insertTopic(topic) }
    let local = NoteCard(topicId: existing.id, title: "Local")
    let other = NoteCard(topicId: unrelated.id, title: "Unrelated")
    for card in [local, other] { try db.insertCard(card) }

    let pending = try await PendingMarginNote(input, into: library, db: db)
    let match = try XCTUnwrap(pending.matches.first)
    XCTAssertEqual(match.existing.id, existing.id)
    XCTAssertThrowsError(try pending.apply(db: db, choices: [:]))
    XCTAssertThrowsError(try pending.apply(db: db, choices: [match.id: .cancel]))
    XCTAssertTrue(library.originalPackages.isEmpty)
    XCTAssertTrue(try db.allDocuments().isEmpty)
    let (opened, missing) = try pending.apply(db: db, choices: [match.id: .merge])
    XCTAssertEqual(opened, existing.id)
    XCTAssertEqual(missing, 0)
    let cards = try db.cardsForTopic(id: existing.id)
    XCTAssertEqual(cards.count, 3)
    let imported = try XCTUnwrap(cards.first { $0.title == "Archive card" })
    XCTAssertEqual(try db.reviewItem(cardId: imported.id)?.repetitions, 3)
    XCTAssertEqual(cards.first { $0.title == "Linked card" }?.groupNoteId, imported.id)
    XCTAssertNotNil(library.imageURL(try XCTUnwrap(imported.highlightPicHash)))
    let book = try XCTUnwrap(db.allDocuments().first)
    XCTAssertEqual(PDFDocument(url: library.source(book))?.pageCount, 2)
    try db.renameDocument(id: book.id, newTitle: "Local title")
    let next = try await PendingMarginNote(input, into: library, db: db)
    let replaced = try next.apply(db: db, choices: [match.id: .replace])
    XCTAssertEqual(replaced.0, match.id)
    XCTAssertNil(try db.getCard(id: local.id))
    XCTAssertNil(try db.getTopic(id: existing.id))
    XCTAssertEqual(try db.getCard(id: other.id)?.title, "Unrelated")
    XCTAssertEqual(try db.allDocuments().map(\.title), ["Local title"])
    XCTAssertEqual(try db.cardsForTopic(id: match.id).count, 2)
    XCTAssertEqual(library.originalPackages.count, 2)
    for original in library.originalPackages {
      XCTAssertEqual(try Data(contentsOf: original), try Data(contentsOf: input))
    }
  }

  @MainActor func testCurrentImportRollsBackFilesAndCatalog() async throws {
    let input = try sampleMarginNote(in: library.root)
    let db = try Database(inMemory: true)
    let topic = Topic(title: "Archive notebook")
    try db.insertTopic(topic)
    let card = NoteCard(topicId: topic.id, title: "Keep me")
    try db.insertCard(card)
    let pending = try await PendingMarginNote(input, into: library, db: db)
    let match = try XCTUnwrap(pending.matches.first)
    try db.execute("CREATE TRIGGER fail_import BEFORE INSERT ON cards BEGIN SELECT RAISE(ABORT, 'test rollback'); END")
    XCTAssertThrowsError(try pending.apply(db: db, choices: [match.id: .replace])) { error in
      XCTAssertTrue(error.localizedDescription.contains("test rollback"), String(describing: error))
    }
    XCTAssertEqual(try db.getCard(id: card.id)?.title, card.title)
    XCTAssertTrue(try db.allDocuments().isEmpty)
    XCTAssertTrue(library.originalPackages.isEmpty)
    let files = try FileManager.default.contentsOfDirectory(at: library.root, includingPropertiesForKeys: nil)
    XCTAssertFalse(files.contains { $0.pathExtension == "pdf" })
    XCTAssertTrue(try FileManager.default.contentsOfDirectory(atPath: library.media.path).isEmpty)
    try db.execute("DROP TRIGGER fail_import")
    var renamed = topic
    renamed.title = "Changed while reviewing"
    try db.updateTopic(renamed)
    XCTAssertThrowsError(try pending.apply(db: db, choices: [match.id: .replace]))
    XCTAssertNotNil(try db.getCard(id: card.id))
  }

  @MainActor func testCurrentImportReusesActiveBytesAndRejectsUnrelatedCardCollision() async throws {
    let db = try Database(inMemory: true)
    let book = try await library.importSource(samplePDF(), db: db)
    let topic = try XCTUnwrap(db.allTopics().first)
    let card = NoteCard(topicId: topic.id, bookMD5: book.md5, title: "Original")
    try db.insertCard(card)
    let file = try library.exportPackage(.notebook(topic.id), db: db)
    defer { try? FileManager.default.removeItem(at: file.url.deletingLastPathComponent()) }
    var renamed = topic
    renamed.title = "Renamed locally"
    try db.updateTopic(renamed)
    let incoming = try await PendingMarginNote(file.url, into: library, db: db)
    XCTAssertEqual(incoming.matches.first?.existing.id, topic.id)
    let (_, missing) = try incoming.apply(db: db, choices: [topic.id: .merge])
    XCTAssertEqual(missing, 0)
    XCTAssertEqual(try db.allDocuments().map(\.id), [book.id])
    XCTAssertEqual(try db.getTopic(id: topic.id)?.bookMD5List, [book.md5])
    XCTAssertEqual(try db.getCard(id: card.id)?.bookMD5, book.md5)
    let other = Topic(title: "Other")
    try db.insertTopic(other)
    var moved = card
    moved.topicId = other.id
    try db.updateCard(moved)
    let collision = try await PendingMarginNote(file.url, into: library, db: db)
    XCTAssertThrowsError(try collision.apply(db: db, choices: [topic.id: .merge]))
    XCTAssertEqual(try db.getCard(id: card.id)?.topicId, other.id)
    XCTAssertEqual(library.originalPackages.count, 1)
  }
}

extension StudyTests {
  @MainActor func testMixedNotebookDecisionsAreAtomic() async throws {
    let source = try Database(inMemory: true)
    let folder = DocumentFolder(name: "Course")
    try source.insertFolder(folder)
    let book = try await library.importSource(samplePDF(), db: source, folder: folder.id)
    let first = try XCTUnwrap(source.allTopics().first)
    let second = Topic(title: "Second", bookMD5List: [book.md5])
    try source.insertTopic(second)
    for topic in [first, second] {
      try source.insertCard(NoteCard(topicId: topic.id, bookMD5: book.md5, title: "Incoming"))
    }
    let input = try library.exportPackage(.folder(folder.id), db: source)
    let target = Library(id: UUID())
    defer {
      try? FileManager.default.removeItem(at: target.root)
      try? FileManager.default.removeItem(at: input.url.deletingLastPathComponent())
    }
    try FileManager.default.createDirectory(at: target.root, withIntermediateDirectories: true)
    let db = try Database(inMemory: true)
    let old = Topic(title: first.title)
    let keep = Topic(title: second.title)
    for topic in [old, keep] {
      try db.insertTopic(topic)
      try db.insertCard(NoteCard(topicId: topic.id, title: "Local"))
    }
    let pending = try await PendingMarginNote(input.url, into: target, db: db)
    XCTAssertEqual(pending.matches.count, 2)
    XCTAssertThrowsError(try pending.apply(db: db, choices: [first.id: .replace, second.id: .cancel]))
    XCTAssertEqual(try db.cardsForTopic(id: old.id).map(\.title), ["Local"])
    XCTAssertTrue(target.originalPackages.isEmpty)
    let (opened, missing) = try pending.apply(db: db, choices: [first.id: .replace, second.id: .merge])
    XCTAssertNil(opened)
    XCTAssertEqual(missing, 0)
    XCTAssertNil(try db.getTopic(id: old.id))
    XCTAssertEqual(try db.cardsForTopic(id: first.id).map(\.title), ["Incoming"])
    XCTAssertEqual(Set(try db.cardsForTopic(id: keep.id).map(\.title)), ["Local", "Incoming"])
    XCTAssertEqual(try db.allDocuments().count, 1)
  }

  @MainActor func testCurrentImportKeepsDifferentSameTitleSource() async throws {
    let input = try sampleMarginNote(in: library.root)
    let db = try Database(inMemory: true)
    let book = Document(title: "Field notes", filePath: "local.pdf", md5: "local", totalPages: 2)
    try db.insertDocument(book)
    let bytes = try Data(contentsOf: annotatedSample(samplePDF(), in: library.root))
    try bytes.write(to: library.source(book))
    let staged = try await PendingMarginNote(input, into: library, db: db)
    XCTAssertTrue(staged.matches.isEmpty)
    let (opened, missing) = try staged.apply(db: db, choices: [:])
    XCTAssertNotNil(opened)
    XCTAssertEqual(missing, 0)
    XCTAssertEqual(try db.allDocuments().count, 2)
    XCTAssertEqual(try Data(contentsOf: library.source(book)), bytes)
    XCTAssertEqual(try db.getDocument(id: book.id)?.md5, book.md5)
  }
}

extension StudyTests {
  func testMoveReportsTheDocumentAndReasonWhenTheOriginalMustStay() throws {
    let source = Library(stagingIn: library.root.appending(path: "Original.marginbackup"))
    let destination = Library(stagingIn: library.root)
    for item in [source, destination] {
      try FileManager.default.createDirectory(at: item.root, withIntermediateDirectories: true)
    }
    let db = try Database(inMemory: true), target = try Database(inMemory: true)
    let book = Document(title: "Field notes", filePath: "Original.pdf", md5: "field", totalPages: 1)
    try db.insertDocument(book)
    let content = Data("source".utf8)
    try content.write(to: source.source(book))
    let retained = try source.move([book], db: db, to: destination, target: target)
    XCTAssertEqual(retained.map(\.title), [book.title])
    XCTAssertTrue(retained.first?.reason.contains("backup") == true)
    XCTAssertTrue(retained.first?.reason.contains(source.source(book).lastPathComponent) == true)
    XCTAssertTrue(try db.allDocuments().isEmpty)
    XCTAssertEqual(try target.allDocuments().map(\.id), [book.id])
    XCTAssertEqual(try Data(contentsOf: source.source(book)), content)
    XCTAssertEqual(try Data(contentsOf: destination.source(book)), content)
  }

  func testLibraryMoveRejectsMissingSourceAndStaleSelection() throws {
    let db = try Database(inMemory: true), target = try Database(inMemory: true)
    let other = Library(id: UUID())
    defer { try? FileManager.default.removeItem(at: other.root) }
    try FileManager.default.createDirectory(at: other.root, withIntermediateDirectories: true)
    XCTAssertNotEqual(library.displayName(in: [library, other]), other.displayName(in: [library, other]))
    let book = Document(title: "Missing", filePath: "/old/Missing.pdf", md5: "missing", totalPages: 1)
    try db.insertDocument(book)
    XCTAssertThrowsError(try library.move([book], db: db, to: other, target: target))
    try Data("local".utf8).write(to: library.source(book))
    var stale = book
    stale.filePath = "old.pdf"
    XCTAssertThrowsError(try library.move([stale], db: db, to: other, target: target))
    XCTAssertTrue(try target.allDocuments().isEmpty)
    try target.insertDocument(book)
    XCTAssertThrowsError(try library.move([book], db: db, to: other, target: target))
    XCTAssertEqual(try db.getDocument(id: book.id)?.filePath, book.filePath)
    XCTAssertEqual(try Data(contentsOf: library.source(book)), Data("local".utf8))
  }

  @MainActor func testLibraryMoveRoundTripPreservesFilesAndHistory() async throws {
    let db = try Database(inMemory: true), target = try Database(inMemory: true)
    let other = Library(id: UUID())
    defer { try? FileManager.default.removeItem(at: other.root) }
    try FileManager.default.createDirectory(at: other.root, withIntermediateDirectories: true)
    let input = try samplePDF()
    let book = try await library.importSource(input, db: db)
    let edited = try annotatedSample(input, in: library.root)
    let first = try PendingPDF(book: book, library: library, action: .replace, url: edited).apply(db: db)
    let second = try PendingPDF(book: first, library: library, action: .replace, url: input).apply(db: db)
    let active = try PendingPDF(book: second, library: library, action: .restore,
                                url: library.source(first)).apply(db: db)
    let media = Document(title: "Audio", filePath: "/old/container/audio.m4a", md5: "audio",
                         totalPages: 0, documentType: "audio")
    try db.insertDocument(media)
    try Data("recording".utf8).write(to: library.source(media))
    let topic = Topic(title: "Together", bookMD5List: [book.md5, media.md5])
    try db.insertTopic(topic)
    let image = try library.saveImage(Data("shared image".utf8))
    let card = NoteCard(topicId: topic.id, bookMD5: book.md5, title: "Notes", highlightPicHash: image)
    try db.insertCard(card)
    try db.setBookmark(md5: book.md5, pageIndex: 1, isBookmarked: true)
    XCTAssertTrue(try library.move([active, media], db: db, to: other, target: target).isEmpty)
    XCTAssertTrue(try db.allDocuments().isEmpty)
    XCTAssertFalse(FileManager.default.fileExists(atPath: library.source(active).path))
    XCTAssertEqual(try target.getDocument(id: media.id)?.filePath, other.source(media).lastPathComponent)
    XCTAssertEqual(try Data(contentsOf: other.source(media)), Data("recording".utf8))
    XCTAssertEqual(try Data(contentsOf: other.source(active)), try Data(contentsOf: edited))
    XCTAssertEqual(try target.getBookmarks(for: book.md5), [1])
    XCTAssertEqual(try target.getCard(id: card.id)?.highlightPicHash, image)
    XCTAssertEqual(try Data(contentsOf: XCTUnwrap(other.imageURL(image))), Data("shared image".utf8))
    XCTAssertNotNil(library.imageURL(image))
    XCTAssertEqual(try other.versions(active, db: target).previous, book.originalPDFName)
    XCTAssertEqual(try other.versions(active, db: target).next, second.filePath)
    XCTAssertTrue(try other.move(target.allDocuments(), db: target, to: library, target: db).isEmpty)
    let redone = try PendingPDF(book: active, library: library, action: .redo, url: library.source(second)).apply(db: db)
    XCTAssertEqual(redone.filePath, second.filePath)
    XCTAssertEqual(try library.versions(redone, db: db).previous, active.filePath)
  }

  @MainActor func testLibraryMoveRollsBackAssetsAndCatalogOnConflict() async throws {
    let db = try Database(inMemory: true), target = try Database(inMemory: true)
    let other = Library(id: UUID())
    defer { try? FileManager.default.removeItem(at: other.root) }
    try FileManager.default.createDirectory(at: other.media, withIntermediateDirectories: true)
    let book = try await library.importSource(samplePDF(), db: db)
    let topic = Topic(title: "Source", bookMD5List: [book.md5])
    try db.insertTopic(topic)
    let image = try library.saveImage(Data("source".utf8))
    let card = NoteCard(topicId: topic.id, bookMD5: book.md5, title: "Keep", highlightPicHash: image)
    try db.insertCard(card)
    let collision = other.media.appending(path: image)
    try Data("different".utf8).write(to: collision)
    XCTAssertThrowsError(try library.move([book], db: db, to: other, target: target))
    XCTAssertEqual(try Data(contentsOf: collision), Data("different".utf8))
    try FileManager.default.removeItem(at: collision)
    try target.insertTopic(topic)
    XCTAssertThrowsError(try library.move([book], db: db, to: other, target: target))
    XCTAssertNil(other.imageURL(image))
    XCTAssertFalse(FileManager.default.fileExists(atPath: other.source(book).path))
    XCTAssertTrue(FileManager.default.fileExists(atPath: library.source(book).path))
    XCTAssertNotNil(try db.getCard(id: card.id))
    XCTAssertTrue(try target.allDocuments().isEmpty)
    XCTAssertThrowsError(try library.move([book], db: db, to: library, target: db))
  }
}

extension StudyTests {
  func testExternalNotebookLinksResolveAliasesOnlyInCurrentLibrary() throws {
    let db = try Database(inMemory: true)
    let other = try Database(inMemory: true)
    let topic = Topic(title: "Linked")
    let card = NoteCard(topicId: topic.id, title: "Owner")
    try db.insertTopic(topic)
    try db.insertCard(card)
    let fragment = UUID()
    try db.recordImportedNoteAlias(fragment: fragment, owner: card.id)
    let notebook = DeepLinkHandler.url(forTopic: topic.id)
    XCTAssertEqual(try NotebookLink(notebook, db: db).topic, topic.id)
    XCTAssertNil(try NotebookLink(notebook, db: db).card)
    XCTAssertEqual(try NotebookLink(card.deepLinkURL, db: db).card, card.id)
    let alias = try NotebookLink(DeepLinkHandler.url(forCard: fragment), db: db)
    XCTAssertEqual(alias.topic, topic.id)
    XCTAssertEqual(alias.card, card.id)
    XCTAssertNotEqual(try NotebookLink(card.deepLinkURL, db: db), try NotebookLink(card.deepLinkURL, db: db))
    XCTAssertThrowsError(try NotebookLink(notebook, db: other))
    XCTAssertThrowsError(try NotebookLink(card.deepLinkURL, db: other))
    for value in ["https://note/\(card.id)", "margin-graph://note/bad", "margin-graph://delete/\(topic.id)",
                  "margin-graph://note/\(card.id)/extra", "margin-graph://user@note/\(card.id)"] {
      XCTAssertThrowsError(try NotebookLink(XCTUnwrap(URL(string: value)), db: db))
    }
  }
}

extension StudyTests {
  @MainActor func testEPUBClickBeforePassageResolution() async throws {
    let db = try Database(inMemory: true)
    let book = try await library.importSource(sampleEPUB(in: library.root), db: db)
    let pages = Pages()
    pages.view.frame = CGRect(x: 0, y: 0, width: 390, height: 640)
    let quote = NoteCard(topicId: UUID(), bookMD5: book.md5, highlightText: "Observation 50.", startPage: 0)
    pages.show(book, library: library, cards: [quote], page: 0)
    pages.reveal(quote)
    for _ in 0..<100 where pages.resolvedTextLines[quote.id]?.first == nil {
      try await Task.sleep(for: .milliseconds(30))
    }
    let line = try XCTUnwrap(pages.resolvedTextLines[quote.id]?.first)
    XCTAssertGreaterThan(line.page, 0)
    XCTAssertEqual(pages.page, line.page)
    XCTAssertTrue(pages.owners(of: [line]).contains(quote.id))
    XCTAssertTrue(pages.cardsOnPage(0, cards: [quote]).isEmpty)
    XCTAssertEqual(pages.cardsOnPage(line.page, cards: [quote]).first?.id, quote.id)
    pages.show(nil, library: library, cards: [])
    XCTAssertTrue(pages.resolvedTextLines.isEmpty)
  }

  @MainActor func testCloudEPUBKeepsOriginalAcrossDownloadRenderAndSync() async throws {
    for legacy in [false, true] {
      let db = try Database(inMemory: true)
      let library = Library(stagingIn: .temporaryDirectory)
      defer { try? FileManager.default.removeItem(at: library.root) }
      try FileManager.default.createDirectory(at: library.root, withIntermediateDirectories: true)
      let local = CloudLibrary(db: db, storage: library.root.appending(path: "Sync"), media: library.media)
      let input = try sampleEPUB(in: library.root)
      let bytes = try Data(contentsOf: input)
      var book = Document(title: "Field notes.epub", filePath: "", md5: bytes.cloudDigest,
                          totalPages: 50, documentType: "epub")
      let id = CloudID.book(book)
      book.id = id.uuid
      var snapshot = CloudSnapshot()
      try snapshot.attach(bytes, suffix: "epub", name: "book")
      try snapshot.record.row(book, "book." + id.uuid.uuidString)
      if legacy {
        book.filePath = book.id.uuidString + "-" + UUID().uuidString + ".pdf"
        try bytes.write(to: library.source(book))
        try db.insertDocument(book)
      } else {
        try local.apply(id, record: snapshot.record, assets: snapshot.files, folders: [])
      }
      let downloaded = try XCTUnwrap(db.getDocument(id: book.id))
      XCTAssertEqual(downloaded.isSourceEPUB, !legacy)
      func checkAsset() throws {
        let record = try XCTUnwrap(local.capture(id, catalog: local.catalog())).record
        XCTAssertEqual(record.fields["asset.book"], snapshot.record.fields["asset.book"])
        XCTAssertNil(record.fields["asset.original"])
      }
      try checkAsset()
      let result = try await library.prepareCloudEPUB(downloaded, db: db)
      XCTAssertTrue(result.isSourceEPUB)
      XCTAssertEqual(try Data(contentsOf: library.ebookSource(result)), bytes)
      let pdf = try XCTUnwrap(PDFDocument(url: library.source(result)))
      XCTAssertTrue(pdf.string?.contains("Observation") == true)
      try checkAsset()
      try local.apply(id, record: snapshot.record, assets: snapshot.files, folders: [])
      XCTAssertEqual(try db.allDocuments().count, 1)
      XCTAssertEqual(try db.getDocument(id: book.id)?.filePath, result.filePath)
      XCTAssertEqual(PDFDocument(url: library.source(result))?.pageCount, pdf.pageCount)
    }
  }

  @MainActor func testEPUBPackageRoundTripAndOriginalIdentity() async throws {
    let input = try sampleEPUB(in: library.root)
    let archive = try sampleMarginNote(in: library.root, document: input)
    let copy = Library(id: UUID())
    defer { try? FileManager.default.removeItem(at: copy.root) }
    let (db, missing) = try await copy.importMarginNote(archive)
    XCTAssertEqual(missing, 0)
    let book = try XCTUnwrap(db.allDocuments().first)
    XCTAssertEqual(book.title, "Field notes")
    XCTAssertEqual(book.documentType, "epub")
    XCTAssertTrue(copy.canReflow(book))
    let pdf = try XCTUnwrap(PDFDocument(url: copy.source(book)))
    XCTAssertEqual(book.totalPages, pdf.pageCount)
    XCTAssertTrue(pdf.string?.contains("Active recall") == true)
    XCTAssertEqual(try Data(contentsOf: copy.ebookSource(book)), try Data(contentsOf: input))
    let topic = try XCTUnwrap(db.allTopics().first)
    var card = try XCTUnwrap(db.cardsForTopic(id: topic.id).first { $0.title == "Archive card" })
    XCTAssertEqual(card.startPage, pdf.pageCount - 1)
    XCTAssertTrue(card.highlightRects.isEmpty)
    XCTAssertEqual(card.highlightText, "Active recall")
    let cards = try db.cardsForTopic(id: topic.id)
    let passage = try XCTUnwrap(cards.first { $0.title == "Linked card" })
    XCTAssertEqual(passage.startPage, pdf.pageCount - 1)
    XCTAssertEqual(passage.endPage, passage.startPage)
    XCTAssertFalse(passage.highlightRects.isEmpty)
    let repeated = try XCTUnwrap(cards.first { $0.title == "Repeated phrase" })
    XCTAssertNil(repeated.startPage)
    XCTAssertTrue(repeated.highlightRects.isEmpty)
    let reader = Pages()
    reader.view.frame = CGRect(x: 0, y: 0, width: 390, height: 640)
    reader.show(book, library: copy, cards: cards, page: 0)
    XCTAssertNil(reader.resolvedTextLines[card.id], "A rendered EPUB caption is only a page link")
    reader.reveal(passage)
    XCTAssertEqual(reader.page, pdf.pageCount - 1)
    XCTAssertTrue(reader.owners(of: passage.highlightRects).contains(passage.id))
    XCTAssertEqual(Set(reader.cardsOnPage(reader.page, cards: cards).map(\.id)), [card.id, passage.id])
    reader.go(0)
    reader.reveal(repeated)
    XCTAssertEqual(reader.page, 0)
    XCTAssertEqual(try exportedBytes(.document(book.id), library: copy, db: db), try Data(contentsOf: archive))

    card.notesText = "Updated while reading"
    try db.updateCard(card)
    let edited = try copy.exportPackage(.document(book.id), db: db)
    defer { try? FileManager.default.removeItem(at: edited.url.deletingLastPathComponent()) }
    let unpacked = library.root.appending(path: "Extracted")
    try FileManager.default.createDirectory(at: unpacked, withIntermediateDirectories: true)
    let files = try Library.unpack(edited.url, into: unpacked)
    XCTAssertFalse(files.contains { $0.pathExtension == "pdf" })
    let source = try XCTUnwrap(files.first { $0.lastPathComponent == "Field notes.epub" })
    XCTAssertEqual(try Data(contentsOf: source), try Data(contentsOf: input))

    let local = try Database(inMemory: true)
    let pending = try await PendingMarginNote(edited.url, into: library, db: local)
    XCTAssertEqual(try pending.apply(db: local, choices: [:]).1, 0)
    let installed = try XCTUnwrap(local.allDocuments().first)
    XCTAssertEqual(try local.getCard(id: card.id)?.notesText, card.notesText)
    XCTAssertEqual(try local.getCard(id: passage.id)?.startPage, installed.totalPages - 1)
    XCTAssertTrue(library.canReflow(installed))
    XCTAssertNotNil(PDFDocument(url: library.source(installed)))
    let same = try await library.importSource(input, db: local)
    XCTAssertEqual(same.id, installed.id)
    XCTAssertEqual(try local.allDocuments().count, 1)
    try FileManager.default.removeItem(at: library.ebookSource(installed))
    XCTAssertThrowsError(try library.exportPackage(.document(installed.id), db: local)) { error in
      XCTAssertTrue(error.localizedDescription.contains("Original EPUB"), error.localizedDescription)
    }
  }

  @MainActor func testEPUBPackageUsesExistingPaginationAndRejectsStaleMatches() async throws {
    let db = try Database(inMemory: true)
    let input = try sampleEPUB(in: library.root)
    let package = try sampleMarginNote(in: library.root, document: input)
    let book = try await library.importSource(input, db: db)
    let pending = try await PendingMarginNote(package, into: library, db: db)
    let topic = try XCTUnwrap(db.allTopics().first)
    let options = TypographyOptions(fontSize: 25, lineSpacing: 2, fontStyle: .monospace)
    let edition = try await library.reflow(book, options: options, separate: false, topic: topic.id, db: db)
    XCTAssertGreaterThan(edition.totalPages, book.totalPages)
    XCTAssertThrowsError(try pending.apply(db: db, choices: [:])) { error in
      XCTAssertTrue(error.localizedDescription.contains("layout changed"), error.localizedDescription)
    }
    XCTAssertTrue(try db.cardsForDocument(md5: edition.md5).isEmpty)
    XCTAssertNil(library.originalPackage)
    let current = try await PendingMarginNote(package, into: library, db: db)
    let (id, missing) = try current.apply(db: db, choices: [:])
    XCTAssertEqual(missing, 0)
    let cards = try db.cardsForTopic(id: XCTUnwrap(id))
    let passage = try XCTUnwrap(cards.first { $0.title == "Linked card" })
    XCTAssertEqual(passage.bookMD5, edition.md5)
    XCTAssertEqual(passage.startPage, edition.totalPages - 1)
    XCTAssertEqual(passage.highlightRects.first?.page, edition.totalPages - 1)
    XCTAssertEqual(try db.allDocuments().count, 1)
  }

  @MainActor func testEPUBPackageKeepsPDFAnchorsAndLocalEdition() async throws {
    let db = try Database(inMemory: true)
    let input = try sampleEPUB(in: library.root)
    let epub = try await library.importSource(input, db: db)
    let pdf = Document(title: "Paper", filePath: "", md5: "paper", totalPages: 2)
    try db.insertDocument(pdf)
    try Library.copyFile(samplePDF(), to: library.source(pdf))
    let topic = Topic(title: "Both", bookMD5List: [epub.md5, pdf.md5])
    try db.insertTopic(topic)
    let rect = HighlightRect(page: 1, x: 40, y: 80, width: 30, height: 10)
    let segments = ["First", "Second"].map { ExcerptSegment(text: $0, rects: [rect]) }
    func excerpt(_ book: Document) -> NoteCard {
      NoteCard(topicId: topic.id, bookMD5: book.md5, title: book.title, highlightText: "First and Second",
               startPage: 1, endPage: 1, highlightRects: [rect], excerptSegments: segments)
    }
    let a = excerpt(epub), b = excerpt(pdf)
    try db.insertCard(a)
    try db.insertCard(b)
    let file = try library.exportPackage(.notebook(topic.id), db: db)
    let copy = Library(id: UUID())
    defer {
      try? FileManager.default.removeItem(at: file.url.deletingLastPathComponent())
      try? FileManager.default.removeItem(at: copy.root)
    }
    XCTAssertEqual(try db.getCard(id: a.id)?.excerptSegments, segments)
    let local = try copy.open()
    let existing = try await copy.importSource(input, db: local)
    let pages = try Data(contentsOf: copy.source(existing))
    let pending = try await PendingMarginNote(file.url, into: copy, db: local)
    XCTAssertEqual(try pending.apply(db: local, choices: [:]).1, 0)
    XCTAssertEqual(try local.allDocuments().count, 2)
    XCTAssertEqual(try Data(contentsOf: copy.source(existing)), pages)
    let ebookCard = try XCTUnwrap(local.getCard(id: a.id))
    XCTAssertEqual(ebookCard.bookMD5, existing.md5)
    XCTAssertEqual(ebookCard.highlightText, a.highlightText)
    XCTAssertNil(ebookCard.startPage)
    XCTAssertTrue(ebookCard.excerptSegments.isEmpty)
    XCTAssertTrue(ebookCard.highlightRects.isEmpty)
    let paperCard = try XCTUnwrap(local.getCard(id: b.id))
    XCTAssertEqual(paperCard.startPage, b.startPage)
    XCTAssertFalse(paperCard.highlightRects.isEmpty)
  }

  @MainActor func testEPUBPackageRejectsBrokenSourceAndRemovesStaging() async throws {
    let input = library.root.appending(path: "Broken.epub")
    try Data("bad archive".utf8).write(to: input)
    let archive = try sampleMarginNote(in: library.root, document: input)
    let copy = Library(id: UUID())
    defer { try? FileManager.default.removeItem(at: copy.root) }
    do { _ = try await copy.importMarginNote(archive); XCTFail("Expected invalid EPUB rejection") } catch {
      XCTAssertTrue(error.localizedDescription.contains("EPUB"), error.localizedDescription)
    }
    XCTAssertFalse(FileManager.default.fileExists(atPath: copy.root.path))
    XCTAssertTrue(FileManager.default.fileExists(atPath: archive.path))
  }

  func testNativeEPUBPaginationAndTypography() async throws {
    let input = try sampleEPUB(in: library.root)
    func render(_ options: TypographyOptions) async throws -> PDFDocument {
      let output = library.root.appending(path: UUID().uuidString + ".pdf")
      let title = try await MobileEBook.convert(input, to: output, title: "Fallback", options: options)
      XCTAssertEqual(title, "Field notes")
      let pdf = try XCTUnwrap(PDFDocument(url: output))
      XCTAssertEqual(pdf.documentAttributes?[PDFDocumentAttribute.authorAttribute] as? String, "Sample author")
      XCTAssertEqual(pdf.outlineRoot?.numberOfChildren, 2)
      XCTAssertTrue(pdf.page(at: 0)?.string?.contains("Observation 1.") == true)
      XCTAssertTrue(pdf.page(at: pdf.pageCount - 1)?.string?.contains("Active recall") == true)
      XCTAssertEqual(pdf.outlineRoot?.child(at: 1)?.destination?.page, pdf.page(at: pdf.pageCount - 1))
      let text = try XCTUnwrap(pdf.string)
      XCTAssertFalse(text.contains("Publisher script ran"))
      for index in 1...50 { XCTAssertTrue(text.contains("Observation \(index)."), "Missing paragraph \(index)") }
      let page = try XCTUnwrap(pdf.page(at: pdf.pageCount - 1))
      let rgb = try XCTUnwrap(CGContext(data: nil, width: 120, height: 170, bitsPerComponent: 8,
        bytesPerRow: 480, space: CGColorSpaceCreateDeviceRGB(), bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue))
      rgb.scaleBy(x: 0.2, y: 0.2)
      page.draw(with: .mediaBox, to: rgb)
      let pixels = try XCTUnwrap(rgb.data).assumingMemoryBound(to: UInt8.self)
      XCTAssertTrue(stride(from: 0, to: 480 * 170, by: 4).contains {
        pixels[$0] > 200 && pixels[$0 + 1] < 50 && pixels[$0 + 2] < 50
      }, "Missing local SVG illustration")
      return pdf
    }
    let small = try await render(.default)
    let large = try await render(TypographyOptions(fontSize: 26, lineSpacing: 2, fontStyle: .serif))
    XCTAssertGreaterThan(small.pageCount, 2)
    XCTAssertGreaterThan(large.pageCount, small.pageCount)
  }
}

extension StudyTests {
  func testNativeEPUBImportReflowAndTransfer() async throws {
    let db = try Database(inMemory: true)
    let input = try sampleEPUB(in: library.root)
    let book = try await library.importSource(input, db: db)
    XCTAssertEqual(book.md5, try MobileEBook.hash(input))
    let same = try await library.importSource(input, db: db)
    XCTAssertEqual(same.id, book.id)
    XCTAssertEqual(try db.allTopics().count, 1)
    let topic = try XCTUnwrap(db.allTopics().first)
    XCTAssertTrue(library.hasEBook(book))
    XCTAssertFalse(try library.needsSeparateEdition(book, db: db))
    let options = TypographyOptions(fontSize: 23, lineSpacing: 1.75, fontStyle: .monospace)
    let originalPages = try Data(contentsOf: library.source(book))
    var preview: PreparedBookLayout? = try await library.prepareLayout(book, options: options)
    let previewURL = try XCTUnwrap(preview?.url)
    let previewBytes = try Data(contentsOf: previewURL)
    XCTAssertEqual(try Data(contentsOf: library.source(book)), originalPages)
    XCTAssertEqual(try db.getDocument(id: book.id)?.filePath, book.filePath)
    let updated = try library.saveLayout(XCTUnwrap(preview), separate: false, topic: topic.id, db: db)
    XCTAssertEqual(try Data(contentsOf: library.source(updated)), previewBytes)
    preview = nil
    XCTAssertFalse(FileManager.default.fileExists(atPath: previewURL.path))
    XCTAssertEqual(updated.id, book.id)
    XCTAssertEqual(updated.md5, book.md5)
    XCTAssertEqual(TypographyOptions.edition(at: library.source(updated)), options)
    XCTAssertEqual(try db.getDocument(id: book.id)?.filePath, updated.filePath)
    try db.setBookmark(md5: book.md5, pageIndex: 1, isBookmarked: true)
    XCTAssertTrue(try library.needsSeparateEdition(updated, db: db))
    try db.setBookmark(md5: book.md5, pageIndex: 1, isBookmarked: false)
    let card = NoteCard(topicId: topic.id, bookMD5: book.md5, title: "Keep this page", startPage: 1)
    try db.insertCard(card)
    XCTAssertTrue(try library.needsSeparateEdition(updated, db: db))
    let before = try Data(contentsOf: library.source(updated))
    let files = try FileManager.default.contentsOfDirectory(atPath: library.root.path).sorted()
    do {
      _ = try await library.reflow(book, options: .default, separate: true, topic: topic.id, db: db)
      XCTFail("A stale editor must not copy a superseded edition")
    } catch is EPUBPublication.Invalid {}
    XCTAssertEqual(try FileManager.default.contentsOfDirectory(atPath: library.root.path).sorted(), files)
    XCTAssertEqual(try db.documentsForTopic(id: topic.id).count, 1)
    do {
      _ = try await library.reflow(updated, options: .default, separate: false, topic: topic.id, db: db)
      XCTFail("Must preserve a newly annotated edition")
    } catch is EPUBPublication.Invalid {}
    let copy = try await library.reflow(updated, options: .default, separate: true, topic: topic.id, db: db)
    XCTAssertNotEqual(copy.md5, book.md5)
    XCTAssertEqual(try db.documentsForTopic(id: topic.id).count, 2)
    XCTAssertEqual(try db.getCard(id: card.id)?.bookMD5, book.md5)
    XCTAssertEqual(try Data(contentsOf: library.source(updated)), before)
    let (folder, missing) = try library.exportFolder(db: db, into: library.root)
    XCTAssertEqual(missing, 0)
    let restored = Library(stagingIn: library.root)
    let (_, lost) = try restored.importFolder(folder)
    XCTAssertEqual(lost, 0)
    XCTAssertEqual(try Data(contentsOf: restored.ebookSource(updated)), try Data(contentsOf: input))
    XCTAssertEqual(TypographyOptions.edition(at: restored.source(updated)), options)
    let target = Library(stagingIn: library.root)
    try FileManager.default.createDirectory(at: target.root, withIntermediateDirectories: true)
    let other = try Database(inMemory: true)
    XCTAssertTrue(try library.move([copy], db: db, to: target, target: other).isEmpty)
    XCTAssertTrue(target.hasEBook(copy))
    XCTAssertFalse(library.hasEBook(copy))
    XCTAssertTrue(library.hasEBook(updated))
  }
}

extension StudyTests {
  func testTextBookImportReflowAndTransfer() async throws {
    let db = try Database(inMemory: true)
    for format in [MobileBookFormat.markdown, .text] {
      let input = try sampleTextBook(format, in: library.root)
      let book = try await library.importSource(input, db: db)
      XCTAssertEqual(book.documentType, format.rawValue)
      XCTAssertEqual(book.title, format == .markdown ? "Field journal" : "Study journal")
      let pdf = try XCTUnwrap(PDFDocument(url: library.source(book)))
      XCTAssertEqual(pdf.outlineRoot?.numberOfChildren, 2)
      XCTAssertEqual(pdf.outlineRoot?.child(at: 1)?.label, format == .markdown ? "Recall" : "Chapter II")
      XCTAssertEqual(pdf.outlineRoot?.child(at: 1)?.destination?.page, pdf.page(at: pdf.pageCount - 1))
      XCTAssertTrue(pdf.string?.contains("Observation 50.") == true)
      XCTAssertTrue(pdf.page(at: pdf.pageCount - 1)?.string?.contains("Review the observations.") == true)
      let same = try await library.importSource(input, db: db)
      XCTAssertEqual(same.id, book.id)
      let other = library.root.appending(path: "Different." + (format == .markdown ? "txt" : "md"))
      try FileManager.default.copyItem(at: input, to: other)
      do {
        _ = try await library.importSource(other, db: db)
        XCTFail("A matching digest with a different format must keep the original edition")
      } catch is EPUBPublication.Invalid {}
      let original = try Data(contentsOf: input)
      XCTAssertEqual(try Data(contentsOf: library.ebookSource(book)), original)
      let topic = try XCTUnwrap(db.allTopics().first { $0.bookMD5List.contains(book.md5) })
      let options = TypographyOptions(fontSize: 26, lineSpacing: 2, fontStyle: .serif)
      let updated = try await library.reflow(book, options: options, separate: false, topic: topic.id, db: db)
      XCTAssertGreaterThan(updated.totalPages, book.totalPages)
      XCTAssertEqual(TypographyOptions.edition(at: library.source(updated)), options)
      try db.setBookmark(md5: updated.md5, pageIndex: 0, isBookmarked: true)
      XCTAssertTrue(try library.needsSeparateEdition(updated, db: db))
      let (folder, missing) = try library.exportFolder(db: db, into: library.root)
      XCTAssertEqual(missing, 0)
      let restored = Library(stagingIn: library.root)
      let (_, lost) = try restored.importFolder(folder)
      XCTAssertEqual(lost, 0)
      XCTAssertEqual(try Data(contentsOf: restored.ebookSource(updated)), original)
      XCTAssertEqual(try Data(contentsOf: restored.source(updated)), try Data(contentsOf: library.source(updated)))
    }
  }
}

extension StudyTests {
  func testFictionBookIllustrationChaptersAndOriginal() async throws {
    let db = try Database(inMemory: true)
    for compressed in [false, true] {
      let input = try sampleFictionBook(in: library.root, compressed: compressed)
      let book = try await library.importSource(input, db: db)
      XCTAssertEqual(book.title, "Atlas & Tide")
      XCTAssertEqual(book.documentType, "fb2")
      let original = try Data(contentsOf: input)
      XCTAssertEqual(try Data(contentsOf: library.ebookSource(book)), original)
      XCTAssertEqual(library.ebookSource(book).pathExtension, compressed ? "zfb2" : "fb2")
      let pdf = try XCTUnwrap(PDFDocument(url: library.source(book)))
      XCTAssertEqual(pdf.documentAttributes?[PDFDocumentAttribute.authorAttribute] as? String, "Ada Marin")
      let labels = (0..<(pdf.outlineRoot?.numberOfChildren ?? 0)).compactMap { pdf.outlineRoot?.child(at: $0)?.label }
      XCTAssertEqual(labels, ["Departure", "Soundings", "Landfall"])
      XCTAssertTrue(pdf.string?.contains("Back on deck.") == true)
      let last = try XCTUnwrap(pdf.page(at: pdf.pageCount - 1))
      XCTAssertEqual(pdf.outlineRoot?.child(at: 2)?.destination?.page, last)
      XCTAssertTrue(last.string?.contains("Harbour lights.") == true)
      let rgb = try XCTUnwrap(CGContext(data: nil, width: 120, height: 170, bitsPerComponent: 8,
        bytesPerRow: 480, space: CGColorSpaceCreateDeviceRGB(), bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue))
      rgb.scaleBy(x: 0.2, y: 0.2)
      last.draw(with: .mediaBox, to: rgb)
      let pixels = try XCTUnwrap(rgb.data).assumingMemoryBound(to: UInt8.self)
      XCTAssertTrue(stride(from: 0, to: 480 * 170, by: 4).contains {
        pixels[$0] > 180 && pixels[$0 + 1] < 60 && pixels[$0 + 2] < 60
      }, "The embedded illustration must appear in the printed PDF.")
      let (folder, missing) = try library.exportFolder(db: db, into: library.root)
      XCTAssertEqual(missing, 0)
      let restored = Library(stagingIn: library.root)
      let (copy, lost) = try restored.importFolder(folder)
      XCTAssertEqual(lost, 0)
      XCTAssertEqual(try Data(contentsOf: restored.ebookSource(book)), original)
      let topic = try XCTUnwrap(copy.allTopics().first { $0.bookMD5List.contains(book.md5) })
      let options = TypographyOptions(fontSize: 23, lineSpacing: 1.75, fontStyle: .serif)
      let updated = try await restored.reflow(book, options: options, separate: false, topic: topic.id, db: copy)
      XCTAssertEqual(TypographyOptions.edition(at: restored.source(updated)), options)
      let target = Library(stagingIn: library.root)
      try FileManager.default.createDirectory(at: target.root, withIntermediateDirectories: true)
      XCTAssertTrue(try restored.move([updated], db: copy, to: target, target: Database(inMemory: true)).isEmpty)
      XCTAssertEqual(try Data(contentsOf: target.ebookSource(updated)), original)
    }
  }
}

extension StudyTests {
  func testComicImportOrdersPagesAndRetainsOriginal() async throws {
    let db = try Database(inMemory: true)
    let input = try sampleComic(in: library.root)
    let original = try Data(contentsOf: input)
    let book = try await library.importSource(input, db: db)
    XCTAssertEqual(book.title, "Light & Shadow")
    XCTAssertEqual(book.documentType, "comic")
    XCTAssertEqual(book.totalPages, 2)
    XCTAssertFalse(library.canReflow(book))
    let pdf = try XCTUnwrap(PDFDocument(url: library.source(book)))
    XCTAssertEqual(pdf.documentAttributes?[PDFDocumentAttribute.authorAttribute] as? String, "Ada Marin")
    for (index, width) in [400, 300].enumerated() {
      let bounds = try XCTUnwrap(pdf.page(at: index)).bounds(for: .mediaBox)
      XCTAssertEqual(bounds.width / bounds.height, CGFloat(width) / 500, accuracy: 0.001)
    }
    let again = try await library.importSource(input, db: db)
    XCTAssertEqual(again.id, book.id)
    let (folder, missing) = try library.exportFolder(db: db, into: library.root)
    XCTAssertEqual(missing, 0)
    let restored = Library(stagingIn: library.root)
    let (copy, lost) = try restored.importFolder(folder)
    XCTAssertEqual(lost, 0)
    XCTAssertEqual(try Data(contentsOf: restored.ebookSource(book)), original)
    let target = Library(stagingIn: library.root)
    try FileManager.default.createDirectory(at: target.root, withIntermediateDirectories: true)
    XCTAssertTrue(try restored.move([book], db: copy, to: target, target: Database(inMemory: true)).isEmpty)
    XCTAssertEqual(try Data(contentsOf: target.ebookSource(book)), original)
    XCTAssertEqual(try Data(contentsOf: target.source(book)), try Data(contentsOf: library.source(book)))
  }
}

extension StudyTests {
  func testWebPageImportIllustrationReflowAndTransfer() async throws {
    for ext in ["html", "htm", "xhtml", "webarchive"] {
      let db = try Database(inMemory: true)
      let input = try sampleWebPage(in: library.root, ext: ext)
      let original = try Data(contentsOf: input)
      let book = try await library.importSource(input, db: db)
      XCTAssertEqual(book.documentType, "html")
      XCTAssertEqual(library.ebookSource(book).pathExtension, ext)
      let pdf = try XCTUnwrap(PDFDocument(url: library.source(book)))
      let page = try XCTUnwrap(pdf.page(at: 0))
      let bounds = page.bounds(for: .mediaBox)
      XCTAssertEqual(pdf.pageCount, 1)
      XCTAssertEqual(bounds.width, 595, accuracy: 1)
      XCTAssertGreaterThan(bounds.height, 842)
      XCTAssertEqual(pdf.outlineRoot?.child(at: 0)?.destination?.page, page)
      XCTAssertTrue(page.string?.contains("End of transect.") == true, ext)
      XCTAssertFalse(page.string?.contains("Publisher script executed") == true, ext)
      let rgb = try XCTUnwrap(CGContext(data: nil, width: 120, height: 170, bitsPerComponent: 8,
        bytesPerRow: 480, space: CGColorSpaceCreateDeviceRGB(), bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue))
      rgb.translateBy(x: 0, y: 170 - bounds.height * 0.2)
      rgb.scaleBy(x: 0.2, y: 0.2)
      page.draw(with: .mediaBox, to: rgb)
      let pixels = try XCTUnwrap(rgb.data).assumingMemoryBound(to: UInt8.self)
      XCTAssertTrue(stride(from: 0, to: 480 * 170, by: 4).contains {
        pixels[$0] > 180 && pixels[$0 + 1] < 60 && pixels[$0 + 2] < 60
      }, "Missing survey plate in " + ext)

      let (folder, missing) = try library.exportFolder(db: db, into: library.root)
      XCTAssertEqual(missing, 0)
      let restored = Library(stagingIn: library.root)
      let (copy, lost) = try restored.importFolder(folder)
      XCTAssertEqual(lost, 0)
      let topic = try XCTUnwrap(copy.allTopics().first { $0.bookMD5List.contains(book.md5) })
      let options = TypographyOptions(fontSize: 30, lineSpacing: 2, fontStyle: .serif)
      let updated = try await restored.reflow(book, options: options, separate: false, topic: topic.id, db: copy)
      let edition = try XCTUnwrap(PDFDocument(url: restored.source(updated)))
      XCTAssertGreaterThan(try XCTUnwrap(edition.page(at: 0)).bounds(for: .mediaBox).height, bounds.height, ext)
      XCTAssertTrue(edition.string?.contains("End of transect.") == true, ext)
      let target = Library(stagingIn: library.root)
      try FileManager.default.createDirectory(at: target.root, withIntermediateDirectories: true)
      XCTAssertTrue(try restored.move([updated], db: copy, to: target, target: Database(inMemory: true)).isEmpty)
      XCTAssertEqual(try Data(contentsOf: target.ebookSource(updated)), original)
    }
  }

  func testRichTextImportRetainsFormattingAndReflows() async throws {
    let db = try Database(inMemory: true)
    let input = try sampleRichText(in: library.root)
    let original = try Data(contentsOf: input)
    let book = try await library.importSource(input, db: db)
    XCTAssertEqual(book.title, "Expedition log")
    XCTAssertEqual(book.documentType, "rtf")
    XCTAssertTrue(library.canReflow(book))
    let pdf = try XCTUnwrap(PDFDocument(url: library.source(book)))
    XCTAssertEqual(pdf.pageCount, 1)
    let bounds = try XCTUnwrap(pdf.page(at: 0)).bounds(for: .mediaBox)
    XCTAssertEqual(bounds.width, 595, accuracy: 1)
    XCTAssertGreaterThan(bounds.height, 842)
    XCTAssertTrue(pdf.string?.contains("Landfall reached.") == true)
    XCTAssertEqual(pdf.outlineRoot?.child(at: 0)?.destination?.page, pdf.page(at: 0))
    func font(_ passage: String, in pdf: PDFDocument) throws -> UIFont {
      let text = try XCTUnwrap(pdf.page(at: 0)?.attributedString)
      let range = (text.string as NSString).range(of: passage)
      XCTAssertNotEqual(range.location, NSNotFound)
      guard range.location != NSNotFound else { throw CocoaError(.fileReadCorruptFile) }
      return try XCTUnwrap(text.attribute(.font, at: range.location, effectiveRange: nil) as? UIFont)
    }
    let initialSize = try font("crossing", in: pdf).pointSize
    let (folder, missing) = try library.exportFolder(db: db, into: library.root)
    XCTAssertEqual(missing, 0)
    let restored = Library(stagingIn: library.root)
    let (copy, lost) = try restored.importFolder(folder)
    XCTAssertEqual(lost, 0)
    let topic = try XCTUnwrap(copy.allTopics().first { $0.bookMD5List.contains(book.md5) })
    let options = TypographyOptions(fontSize: 24, lineSpacing: 1.75, fontStyle: .serif)
    let updated = try await restored.reflow(book, options: options, separate: false, topic: topic.id, db: copy)
    let edition = try XCTUnwrap(PDFDocument(url: restored.source(updated)))
    // PDFKit substitutes fonts when extracting the system variable font. Georgia
    // has named bold and italic faces whose traits survive PDF text extraction.
    let title = try font("Expedition log", in: edition)
    XCTAssertTrue(title.fontDescriptor.symbolicTraits.contains(.traitBold), title.fontName)
    let italic = try font("crossing", in: edition)
    XCTAssertTrue(italic.fontDescriptor.symbolicTraits.contains(.traitItalic), italic.fontName)
    XCTAssertGreaterThan(italic.pointSize, initialSize)
    XCTAssertTrue(edition.string?.contains("Landfall reached.") == true)
    let target = Library(stagingIn: library.root)
    try FileManager.default.createDirectory(at: target.root, withIntermediateDirectories: true)
    XCTAssertTrue(try restored.move([updated], db: copy, to: target, target: Database(inMemory: true)).isEmpty)
    XCTAssertEqual(try Data(contentsOf: target.ebookSource(updated)), original)
  }
}

extension StudyTests {
  @MainActor func testImportedTableKeepsSurroundingTextAndEmptyCells() throws {
    let rtf = #"{\rtf1\ansi\fs36\b Checklist\b0\par\trowd\cellx2500\cellx3500\intbl Question\cell Yes\cell\row}"#
    let block = RichNoteComment(text: "Checklist\nQuestion\nYes", rtf: Data(rtf.utf8))
    let contents = "Before\n" + block.text + "\nAfter"
    var card = NoteCard(topicId: UUID(), notesText: contents, richComments: [block])
    let draft = NoteDraft(card: card)
    XCTAssertFalse(draft.readOnly)
    XCTAssertEqual(draft.view.text, contents)
    let storage = draft.view.textStorage
    storage.deleteCharacters(in: (contents as NSString).range(of: "Yes"))
    draft.textViewDidChange(draft.view)
    try draft.apply(to: &card)
    XCTAssertEqual(card.notesText, contents.replacingOccurrences(of: "Yes", with: ""))
    XCTAssertTrue(FormattedNote.containsTable(try XCTUnwrap(card.richComments?.first)))
    XCTAssertFalse(NoteDraft(card: card).readOnly)
  }

  @MainActor func testMacTableCellEditing() throws {
    let comment = sampleTableComment()
    var card = NoteCard(topicId: UUID(), notesText: comment.text, richComments: [comment])
    let draft = NoteDraft(card: card)
    XCTAssertFalse(draft.readOnly)
    try draft.apply(to: &card)
    XCTAssertEqual(card.richComments, [comment])
    let view = draft.view
    view.frame = CGRect(x: 0, y: 0, width: 420, height: 600)
    view.layoutIfNeeded()
    func caret(_ word: String) throws -> CGRect {
      let range = (view.text as NSString).range(of: word)
      return view.caretRect(for: try XCTUnwrap(view.position(from: view.beginningOfDocument, offset: range.location)))
    }
    let first = try caret("Question"), second = try caret("Answer")
    let bottomLeft = try caret("Weather?"), bottomRight = try caret("Calm")
    XCTAssertGreaterThan(bottomLeft.minY, second.maxY)
    XCTAssertEqual(bottomLeft.midY, bottomRight.midY, accuracy: 2)
    XCTAssertEqual(bottomRight.minX, second.minX, accuracy: 1)
    XCTAssertGreaterThan(second.minX, first.minX + 20)
    let range = (view.text as NSString).range(of: "Calm")
    view.textStorage.replaceCharacters(in: range, with: "Calmer 🌿")
    draft.textViewDidChange(view)
    try draft.apply(to: &card)
    XCTAssertTrue(card.notesText.contains("Calmer 🌿"))
    let edited = try XCTUnwrap(card.richComments?.first)
    let attachment = XCTAttachment(data: edited.rtf, uniformTypeIdentifier: "public.rtf")
    attachment.name = "Edited checklist table"
    attachment.lifetime = .keepAlways
    add(attachment)
    XCTAssertTrue(FormattedNote.containsTable(edited))
    XCTAssertEqual(try FormattedNote.decode(card.notesText, [edited]).string, card.notesText)
  }
}

extension StudyTests {
  func testWordImportAndReflow() async throws {
    let input = try XCTUnwrap(Bundle(for: Self.self).url(forResource: "Tide survey", withExtension: "docx"))
    let db = try Database(inMemory: true)
    let book = try await library.importSource(input, db: db)
    XCTAssertEqual(book.documentType, "docx")
    XCTAssertEqual(book.title, "Tide survey")
    let pdf = try XCTUnwrap(PDFDocument(url: library.source(book)))
    let page = try XCTUnwrap(pdf.page(at: 0))
    let bounds = page.bounds(for: .mediaBox)
    XCTAssertEqual(pdf.pageCount, 1)
    XCTAssertEqual(bounds.width, 595, accuracy: 1)
    XCTAssertGreaterThan(bounds.height, 842)
    for text in ["low tide", "1. Measure", "2. Record", "Three meters", "Survey complete."] {
      XCTAssertTrue((page.string ?? "").replacingOccurrences(of: "\u{00a0}", with: " ").contains(text), text)
    }
    let toc = try XCTUnwrap(pdf.outlineRoot)
    XCTAssertEqual(toc.child(at: 0)?.label, "Tide survey")
    XCTAssertEqual(toc.child(at: 1)?.label, "Soundings")
    XCTAssertLessThan(try XCTUnwrap(toc.child(at: 1)?.destination?.point.y),
                      try XCTUnwrap(toc.child(at: 0)?.destination?.point.y))
    let heading = try XCTUnwrap(pdf.findString("Soundings", withOptions: []).last)
    XCTAssertEqual(try XCTUnwrap(toc.child(at: 1)?.destination?.point.y), heading.bounds(for: page).maxY, accuracy: 22)
    let rgb = try XCTUnwrap(CGContext(data: nil, width: 150, height: 210, bitsPerComponent: 8, bytesPerRow: 600,
      space: CGColorSpaceCreateDeviceRGB(), bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue))
    rgb.translateBy(x: 0, y: 210 - bounds.height * 0.25)
    rgb.scaleBy(x: 0.25, y: 0.25)
    page.draw(with: .mediaBox, to: rgb)
    let pixels = try XCTUnwrap(rgb.data).assumingMemoryBound(to: UInt8.self)
    XCTAssertTrue(stride(from: 0, to: 600 * 210, by: 4).contains {
      pixels[$0] > 180 && pixels[$0+1] < 50 && pixels[$0+2] < 50
    }, "Missing embedded survey illustration")

    let topic = try XCTUnwrap(db.allTopics().first)
    let updated = try await library.reflow(book, options: TypographyOptions(fontSize: 23, lineSpacing: 2, fontStyle: .serif),
                                          separate: false, topic: topic.id, db: db)
    let larger = try XCTUnwrap(PDFDocument(url: library.source(updated)))
    XCTAssertGreaterThan(try XCTUnwrap(larger.page(at: 0)).bounds(for: .mediaBox).height, bounds.height)
    XCTAssertTrue(larger.string?.contains("Survey complete.") == true)
    let (folder, missing) = try library.exportFolder(db: db, into: library.root)
    XCTAssertEqual(missing, 0)
    let restored = Library(stagingIn: library.root)
    let (_, lost) = try restored.importFolder(folder)
    XCTAssertEqual(lost, 0)
    XCTAssertEqual(try Data(contentsOf: restored.ebookSource(updated)), try Data(contentsOf: input))
  }
}

extension StudyTests {
  func testWordPackageWithRelocatedMainPart() throws {
    let directory = library.root.appending(path: "word-parts", directoryHint: .isDirectory)
    let parts = directory.appending(path: "parts", directoryHint: .isDirectory)
    let fm = FileManager.default
    try fm.createDirectory(at: directory.appending(path: "_rels"), withIntermediateDirectories: true)
    try fm.createDirectory(at: parts, withIntermediateDirectories: true)
    let relationship = directory.appending(path: "_rels/.rels")
    func pointTo(_ target: String) throws {
      let xml = "<Relationships><Relationship Id='book' Type='http://schemas.openxmlformats.org/officeDocument/2006/relationships/officeDocument' Target='" + target + "'/></Relationships>"
      try xml.write(to: relationship, atomically: true, encoding: .utf8)
    }
    try pointTo("/parts/reading%20copy.xml")
    let body = "<document><body><p><r><t>Opening</t></r></p><del><r><t>Discarded draft</t></r></del></body></document>"
    let main = parts.appending(path: "reading copy.xml")
    try body.write(to: main, atomically: true, encoding: .utf8)
    let book = try WordPublication(package: directory, directory: library.root, fallback: "Lab notes")
    XCTAssertEqual(book.title, "Lab notes")
    let html = try String(contentsOf: XCTUnwrap(book.chapters.first), encoding: .utf8)
    XCTAssertTrue(html.contains("Opening"))
    XCTAssertFalse(html.contains("Discarded draft"))
    try pointTo("../index.html")
    XCTAssertThrowsError(try WordPublication(package: directory, directory: library.root, fallback: "Invalid"))
  }
}

extension StudyTests {
  @MainActor func testEmbeddedPDFLinkRecordsHistoryAndRoundTrips() async throws {
    let db = try Database(inMemory: true)
    let source = try samplePDF()
    let fixture = try XCTUnwrap(PDFDocument(url: source))
    let firstPage = try XCTUnwrap(fixture.page(at: 0))
    let secondPage = try XCTUnwrap(fixture.page(at: 1))
    let actionBounds = CGRect(x: 40, y: 460, width: 120, height: 28)
    let directBounds = CGRect(x: 40, y: 400, width: 120, height: 28)
    let actionDest = PDFDestination(page: secondPage, at: CGPoint(x: 0, y: secondPage.bounds(for: .cropBox).maxY - 185))
    let directDest = PDFDestination(page: secondPage, at: CGPoint(x: 0, y: secondPage.bounds(for: .cropBox).maxY - 120))
    let actionLink = PDFAnnotation(bounds: actionBounds, forType: .link, withProperties: nil)
    actionLink.action = PDFActionGoTo(destination: actionDest)
    firstPage.addAnnotation(actionLink)
    let directLink = PDFAnnotation(bounds: directBounds, forType: .link, withProperties: nil)
    directLink.destination = directDest
    firstPage.addAnnotation(directLink)
    let linkedURL = library.root.appending(path: "Linked-\(UUID().uuidString).pdf")
    XCTAssertTrue(fixture.write(to: linkedURL))
    let book = try await library.importSource(linkedURL, db: db)

    let pages = Pages()
    let view = pages.view
    let host = ReaderPDFHost(view)
    host.frame = CGRect(x: 0, y: 0, width: 480, height: 300)
    host.layoutIfNeeded()
    pages.show(book, library: library, cards: [])
    let loadedFirst = try XCTUnwrap(view.document?.page(at: 0))
    func destination(_ page: PDFPage, offset: CGFloat) -> PDFDestination {
      PDFDestination(page: page, at: CGPoint(x: 0, y: page.bounds(for: .cropBox).maxY - offset))
    }

    // 1. GoTo action link records origin passage and supports Back/Forward.
    view.go(to: destination(loadedFirst, offset: 75))
    view.layoutIfNeeded()
    XCTAssertFalse(pages.trail.canGoBack)
    XCTAssertFalse(pages.trail.canGoForward)
    let reloadedActionLink = try XCTUnwrap(loadedFirst.annotations.first {
      $0.type == "Link" && $0.bounds.intersects(actionBounds)
    })
    let goToAction = try XCTUnwrap(reloadedActionLink.action as? PDFActionGoTo)
    let actionCenter = view.convert(CGPoint(x: actionBounds.midX, y: actionBounds.midY), from: loadedFirst)
    XCTAssertTrue(view.isLinkAnnotation(at: actionCenter))
    let emptyPaper = view.convert(CGPoint(x: 300, y: 200), from: loadedFirst)
    XCTAssertFalse(view.isLinkAnnotation(at: emptyPaper))

    view.perform(goToAction)
    XCTAssertEqual(pages.page, 1)
    XCTAssertEqual(try XCTUnwrap(view.readingPositionAtTop()).offset, 185, accuracy: 2)
    XCTAssertTrue(pages.trail.canGoBack)
    XCTAssertFalse(pages.trail.canGoForward)
    XCTAssertEqual(pages.trail.visits.count, 2)

    pages.stepHistory(forward: false)
    XCTAssertEqual(pages.page, 0)
    XCTAssertEqual(try XCTUnwrap(view.readingPositionAtTop()).offset, 75, accuracy: 2)
    XCTAssertFalse(pages.trail.canGoBack)
    XCTAssertTrue(pages.trail.canGoForward)

    pages.stepHistory(forward: true)
    XCTAssertEqual(pages.page, 1)
    XCTAssertEqual(try XCTUnwrap(view.readingPositionAtTop()).offset, 185, accuracy: 2)
    XCTAssertTrue(pages.trail.canGoBack)
    XCTAssertFalse(pages.trail.canGoForward)

    // 2. Invalid foreign-document GoTo and external URL leave history untouched.
    final class LinkSpy: NSObject, PDFViewDelegate {
      var urls: [URL] = []
      func pdfViewWillClick(onLink sender: PDFView, with url: URL) {
        urls.append(url)
      }
    }
    let otherDoc = try XCTUnwrap(PDFDocument(url: samplePDF(numbered: true)))
    let foreignPage = try XCTUnwrap(otherDoc.page(at: 1))
    let beforeVisits = pages.trail.visits
    let beforePage = pages.page
    view.perform(PDFActionGoTo(destination: PDFDestination(page: foreignPage, at: .zero)))
    XCTAssertEqual(pages.page, beforePage)
    XCTAssertEqual(pages.trail.visits, beforeVisits)
    let spy = LinkSpy()
    let externalURL = try XCTUnwrap(URL(string: "https://example.com"))
    view.delegate = spy
    defer { view.delegate = nil }
    view.perform(PDFActionURL(url: externalURL))
    XCTAssertEqual(spy.urls, [externalURL])
    XCTAssertEqual(pages.page, beforePage)
    XCTAssertEqual(pages.trail.visits, beforeVisits)

    // 3. Direct-destination link records origin once whether routed via action or go(to:).
    let directPages = Pages()
    let directView = directPages.view
    let directHost = ReaderPDFHost(directView)
    directHost.frame = CGRect(x: 0, y: 0, width: 480, height: 300)
    directHost.layoutIfNeeded()
    directPages.show(book, library: library, cards: [])
    let directFirst = try XCTUnwrap(directView.document?.page(at: 0))
    directView.go(to: destination(directFirst, offset: 60))
    directView.layoutIfNeeded()
    XCTAssertFalse(directPages.trail.canGoBack)
    let reloadedDirectLink = try XCTUnwrap(directFirst.annotations.first {
      $0.type == "Link" && $0.bounds.intersects(directBounds)
    })
    if let synthesized = reloadedDirectLink.action as? PDFActionGoTo {
      NotificationCenter.default.post(name: .PDFViewAnnotationWillHit, object: directView,
                                      userInfo: ["PDFAnnotationHit": reloadedDirectLink])
      directView.perform(synthesized)
    } else {
      let target = try XCTUnwrap(reloadedDirectLink.destination)
      NotificationCenter.default.post(name: .PDFViewAnnotationWillHit, object: directView,
                                      userInfo: ["PDFAnnotationHit": reloadedDirectLink])
      directView.go(to: target)
    }
    XCTAssertEqual(directPages.page, 1)
    XCTAssertEqual(directPages.trail.visits.count, 2)
    XCTAssertTrue(directPages.trail.canGoBack)
    directPages.stepHistory(forward: false)
    XCTAssertEqual(directPages.page, 0)
    XCTAssertEqual(try XCTUnwrap(directView.readingPositionAtTop()).offset, 60, accuracy: 2)
    directPages.stepHistory(forward: true)
    XCTAssertEqual(directPages.page, 1)
    XCTAssertEqual(try XCTUnwrap(directView.readingPositionAtTop()).offset, 120, accuracy: 2)
    // A plain programmatic go(to:) without an annotation hit does not append history.
    let settledVisits = directPages.trail.visits
    directView.go(to: destination(directFirst, offset: 40))
    XCTAssertEqual(directPages.trail.visits, settledVisits)
  }

  @MainActor func testPDFHistoryRestoresSamePageAfterReopeningATab() async throws {
    let db = try Database(inMemory: true)
    let book = try await library.importSource(samplePDF(), db: db)
    let other = try await library.importSource(samplePDF(numbered: true), db: db)
    let pages = Pages()
    let view = pages.view
    let host = ReaderPDFHost(view)
    host.frame = CGRect(x: 0, y: 0, width: 480, height: 300)
    host.layoutIfNeeded()
    pages.show(book, library: library, cards: [])
    let first = try XCTUnwrap(view.document?.page(at: 0))
    func destination(_ offset: CGFloat) -> PDFDestination {
      PDFDestination(page: first, at: CGPoint(x: 0, y: first.bounds(for: .cropBox).maxY - offset))
    }
    view.go(to: destination(75))
    view.layoutIfNeeded()
    pages.go(to: destination(185))
    XCTAssertEqual(try XCTUnwrap(view.readingPositionAtTop()).offset, 185, accuracy: 2)
    XCTAssertTrue(pages.trail.canGoBack)
    pages.show(other, library: library, cards: [])
    XCTAssertFalse(pages.trail.canGoBack)
    var saved = book
    saved.lastPageOffsetY = 185
    host.frame.size.width = 420
    host.layoutIfNeeded()
    pages.show(saved, library: library, cards: [])
    pages.stepHistory(forward: false)
    XCTAssertEqual(try XCTUnwrap(view.readingPositionAtTop()).offset, 75, accuracy: 2)
    pages.stepHistory(forward: true)
    XCTAssertEqual(try XCTUnwrap(view.readingPositionAtTop()).offset, 185, accuracy: 2)
  }

  @MainActor func testCrossBookExcerptHasOneReturnPoint() async throws {
    let db = try Database(inMemory: true)
    let a = try await library.importSource(samplePDF(), db: db)
    let b = try await library.importSource(samplePDF(numbered: true), db: db)
    let pages = Pages(notebookHistory: true)
    let host = ReaderPDFHost(pages.view)
    host.frame = CGRect(x: 0, y: 0, width: 480, height: 300)
    host.layoutIfNeeded()
    pages.show(a, library: library, cards: [])
    let first = try XCTUnwrap(pages.view.document?.page(at: 0))
    pages.view.go(to: PDFDestination(page: first, at: CGPoint(x: 0, y: first.bounds(for: .cropBox).maxY - 95)))
    pages.view.layoutIfNeeded()
    pages.switchToExcerpt {
      pages.show(b, library: library, cards: [])
      pages.reveal(NoteCard(topicId: UUID(), bookMD5: b.md5, startPage: 1))
    }
    XCTAssertEqual(pages.page, 1)
    XCTAssertEqual(pages.trail.visits.count, 2)
    pages.stepHistory(forward: false) { visit in
      XCTAssertEqual(visit.document, a.md5)
      XCTAssertEqual(visit.offset, 95, accuracy: 2)
      var saved = a
      saved.lastPageOffsetY = visit.offset
      pages.show(saved, library: self.library, cards: [], replay: true)
      return true
    }
    XCTAssertTrue(pages.trail.canGoForward)
    XCTAssertFalse(pages.trail.canGoBack)
    pages.stepHistory(forward: true) { visit in
      XCTAssertEqual(visit.document, b.md5)
      XCTAssertEqual(visit.page, 1)
      pages.show(b, library: self.library, cards: [], page: visit.page, replay: true)
      return true
    }
    XCTAssertEqual(pages.page, 1)
    pages.retainHistory([b])
    XCTAssertFalse(pages.trail.canGoBack)
  }

  @MainActor func testPDFHistoryIsScopedToDocument() async throws {
    let db = try Database(inMemory: true)
    let book = try await library.importSource(samplePDF(), db: db)
    let other = try await library.importSource(samplePDF(numbered: true), db: db)
    let pages = Pages()
    pages.show(book, library: library, cards: [], page: 0)
    pages.go(1)
    pages.setDisplayMode(.singlePage)
    XCTAssertEqual(pages.trail.visits.map(\.page), [0, 1])
    pages.show(other, library: library, cards: [], page: 0)
    XCTAssertFalse(pages.trail.canGoBack)
    pages.show(book, library: library, cards: [], page: 1)
    pages.stepHistory(forward: false)
    XCTAssertEqual(pages.page, 0)
    XCTAssertTrue(pages.trail.canGoForward)
  }

  func testPageJumpAndHistory() {
    XCTAssertEqual(PDFPageBadge.destination("  2\n", count: 2), 1)
    for invalid in ["", "0", "-1", "3", "1.2", String(repeating: "9", count: 30)] {
      XCTAssertNil(PDFPageBadge.destination(invalid, count: 2))
    }
    var trail = PDFPageTrail()
    trail.visit(from: .init(0), to: .init(0))
    XCTAssertFalse(trail.canGoBack)
    trail.visit(from: .init(0), to: .init(5))
    trail.visit(from: .init(5), to: .init(2))
    XCTAssertEqual(trail.step(forward: false, leaving: .init(2))?.page, 5)
    XCTAssertEqual(trail.step(forward: true, leaving: .init(5))?.page, 2)
    XCTAssertEqual(trail.step(forward: false, leaving: .init(2))?.page, 5)
    // The reader scrolled to 6, then jumped. Return to 6 before the older jump.
    trail.visit(from: .init(6), to: .init(9))
    XCTAssertFalse(trail.canGoForward)
    XCTAssertEqual(trail.visits.map(\.page), [0, 5, 6, 9])
    XCTAssertEqual(trail.step(forward: false, leaving: .init(9))?.page, 6)
  }
}

@MainActor private func waitForPDFFind(_ pages: Pages) async throws {
  let clock = ContinuousClock()
  let deadline = clock.now.advanced(by: .seconds(5))
  while pages.finding, clock.now < deadline { try await Task.sleep(for: .milliseconds(20)) }
  XCTAssertFalse(pages.finding, "PDFKit should finish searching for " + pages.query)
}

extension StudyTests {
  @MainActor func testPDFFindLayoutUsesActualMatchCountWidth() {
    func bar(count: Int) -> UIHostingController<some View> {
      UIHostingController(rootView: NotebookSearchBar(pdfQuery: "notes", index: max(0, count - 1),
                                                     count: count, step: { _ in }, close: {}) {
        TextField("Search in document…", text: .constant("notes"))
      })
    }
    let regular = bar(count: 2)
    let large = bar(count: 1_000_000)
    for (width, regularHeight, largeHeight): (CGFloat, CGFloat, CGFloat) in
      [(566, 44, 44), (320, 44, 88), (245, 88, 88), (720, 44, 44)] {
      let size = CGSize(width: width, height: 200)
      XCTAssertEqual(regular.sizeThatFits(in: size).height, regularHeight, accuracy: 1)
      XCTAssertEqual(large.sizeThatFits(in: size).height, largeHeight, accuracy: 1)
    }
  }

  @MainActor func testPDFFindSwitchRebuildsMatchesAndClampsTheIndex() async throws {
    let db = try Database(inMemory: true)
    let first = try await library.importSource(samplePDF(), db: db)
    let copy = Document(title: "Copy", filePath: "Copy.pdf", md5: "copy", totalPages: 2)
    try FileManager.default.copyItem(at: library.source(first), to: library.source(copy))
    let single = Document(title: "Single", filePath: "Single.pdf", md5: "single", totalPages: 1)
    try UIGraphicsPDFRenderer(bounds: CGRect(x: 0, y: 0, width: 420, height: 590))
      .writePDF(to: library.source(single)) { context in
        context.beginPage()
        "Notes".draw(at: CGPoint(x: 20, y: 120), withAttributes: [.font: UIFont.systemFont(ofSize: 20)])
      }
    let pages = Pages()
    pages.show(first, library: library, cards: [])
    pages.query = "notes"
    try await waitForPDFFind(pages)
    pages.stepMatch(forward: true)
    let outgoing = pages.view.document
    pages.show(copy, library: library, cards: [], continuingFind: true)
    try await waitForPDFFind(pages)
    XCTAssertEqual(pages.query, "notes")
    XCTAssertEqual(pages.matchCount, 2)
    XCTAssertEqual(pages.matchIndex, 1)
    XCTAssertEqual(pages.page, 1)
    XCTAssertFalse(outgoing === pages.view.document)
    XCTAssertTrue(pages.view.currentSelection?.pages.first?.document === pages.view.document)
    pages.show(single, library: library, cards: [], continuingFind: true)
    try await waitForPDFFind(pages)
    XCTAssertEqual(pages.matchCount, 1)
    XCTAssertEqual(pages.matchIndex, 0)
    XCTAssertEqual(pages.view.currentSelection?.string, "Notes")
    pages.query = "recall"
    pages.show(first, library: library, cards: [], continuingFind: true)
    try await waitForPDFFind(pages)
    XCTAssertEqual(pages.page, 1)
    // A card link or explicit page jump must win over the previous Find.
    pages.show(copy, library: library, cards: [], page: 0)
    try await Task.sleep(for: .milliseconds(300))
    XCTAssertTrue(pages.query.isEmpty)
    XCTAssertEqual(pages.page, 0)
    XCTAssertNil(pages.view.currentSelection?.string)
  }

  @MainActor func testLivePDFFindNavigationAndReset() async throws {
    let db = try Database(inMemory: true)
    let book = try await library.importSource(samplePDF(), db: db)
    let pages = Pages()
    pages.show(book, library: library, cards: [])
    // Change queries while the old PDFKit operation is delivering events.
    let token = NotificationCenter.default.addObserver(forName: .PDFDocumentDidBeginFind,
      object: pages.view.document, queue: .main) { _ in
      MainActor.assumeIsolated {
        if pages.query == "discard" { pages.query = "NoTeS" }
      }
    }
    defer { NotificationCenter.default.removeObserver(token) }
    pages.query = "discard"
    try await waitForPDFFind(pages)
    XCTAssertEqual(pages.matchCount, 2)
    XCTAssertEqual(pages.matchIndex, 0)
    XCTAssertEqual(pages.page, 0)
    pages.stepMatch(forward: false)
    XCTAssertEqual(pages.view.highlightedSelections?.first?.pages.first, pages.view.document?.page(at: 1))
    XCTAssertEqual(pages.matchIndex, 1)
    XCTAssertEqual(pages.page, 1)
    XCTAssertEqual(pages.view.currentSelection?.string?.lowercased(), "notes")
    pages.stepMatch(forward: true)
    XCTAssertEqual(pages.matchIndex, 0)
    XCTAssertEqual(pages.page, 0)
    pages.query = "missing phrase"
    try await waitForPDFFind(pages)
    XCTAssertEqual(pages.matchCount, 0)
    XCTAssertTrue(pages.view.highlightedSelections?.isEmpty ?? true)
    XCTAssertNil(pages.view.currentSelection?.string)
    pages.query = "notes"
    pages.show(nil, library: library, cards: [])
    try await Task.sleep(for: .milliseconds(300))
    XCTAssertEqual(pages.query, "")
    XCTAssertEqual(pages.matchCount, 0)
    XCTAssertFalse(pages.finding)
  }
}

extension StudyTests {
  @MainActor
  func testNotebookRemovalProtectsOpenReadersUntilReleased() throws {
    let store = Store()
    let db = try Database(inMemory: true)
    store.db = db
    let topic = Topic(title: "Draft")
    try db.insertTopic(topic)
    try store.refresh()
    let request = NotebookRemoval(topics: store.topics, counts: store.counts)
    var first: Pages? = Pages()
    var second: Pages? = Pages()
    store.registerReader(try XCTUnwrap(first), topic: topic.id)
    store.registerReader(try XCTUnwrap(second), topic: topic.id)
    first = nil
    XCTAssertThrowsError(try store.removeNotebooks(request)) { error in
      XCTAssertEqual(error as? NotebookShelfError, .openReader)
    }
    XCTAssertEqual(try db.allTopics().count, 1)
    second = nil
    try store.removeNotebooks(request)
    XCTAssertTrue(store.topics.isEmpty)
  }
}

extension StudyTests {
  func testReviewTagEditorHistory() throws {
    let db = try Database(inMemory: true)
    let topic = Topic(title: "Tags")
    try db.insertTopic(topic)
    try db.saveReviewTags(["Important", "Later"], original: [:])
    let decks = Set(try db.reviewTags().enabled.values)
    let card = NoteCard(topicId: topic.id, title: "What makes this passage important?", tags: ["important", "Later"])
    let edit = try XCTUnwrap(db.transaction {
      try MapCardEdit.save(card, replacing: nil, layer: nil, links: LinkDraft(card: card, links: []),
                           deck: nil, in: db)
    })
    let members = try db.memberships(of: card.id)
    XCTAssertEqual(Set(members.keys), decks)
    let review = try XCTUnwrap(db.reviewItem(cardId: card.id))
    let schedule = try StudySchedule.load(db)
    XCTAssertEqual(schedule.ids, [card.id])
    for deck in decks { XCTAssertEqual(schedule.groups[.deck(deck)], [card.id]) }
    try edit.apply(in: db, forward: false)
    XCTAssertNil(try db.getCard(id: card.id))
    XCTAssertNil(try db.reviewItem(cardId: card.id))
    try edit.apply(in: db, forward: true)
    XCTAssertEqual(try db.memberships(of: card.id), members)
    XCTAssertEqual(try db.reviewItem(cardId: card.id), review)
    let deletion = try db.removeNotebookCard(edit.after)
    try deletion.apply(in: db, redoing: false)
    XCTAssertEqual(try db.memberships(of: card.id), members)

    _ = try db.recordCardReview(id: card.id, quality: ReviewGrade.good.rawValue)
    let history = try XCTUnwrap(db.reviewItem(cardId: card.id))
    let original = try XCTUnwrap(db.getCard(id: card.id))
    var draft = original
    draft.tags = []
    let untag = try XCTUnwrap(db.transaction {
      try MapCardEdit.save(draft, replacing: original, layer: nil, links: LinkDraft(card: draft, links: []),
                           deck: nil, in: db)
    })
    XCTAssertTrue(try db.memberships(of: card.id).isEmpty)
    XCTAssertEqual(try db.reviewItem(cardId: card.id), history)
    try untag.apply(in: db, forward: false)
    XCTAssertEqual(try db.getCard(id: card.id)?.tags, original.tags)
    XCTAssertEqual(try db.memberships(of: card.id), members)
    XCTAssertEqual(try db.reviewItem(cardId: card.id), history)
    try untag.apply(in: db, forward: true)
    XCTAssertEqual(try db.getCard(id: card.id)?.tags, [])
    XCTAssertTrue(try db.memberships(of: card.id).isEmpty)
    XCTAssertEqual(try db.reviewItem(cardId: card.id), history)
  }
}

#if targetEnvironment(simulator)
extension StudyTests {
  // Run after testLiveTwoLibraries, using a profile for its disposable DAV directory.
  func testOpenCloudFromMac() async throws {
    let profile = URL.cachesDirectory.appendingPathComponent("CloudStudyTest.json")
    guard FileManager.default.fileExists(atPath: profile.path) else {
      throw XCTSkip("Install a temporary CloudStudyTest.json in the simulator cache for live sync tests.")
    }
    let connection = try JSONDecoder().decode(CloudAccount.self, from: Data(contentsOf: profile))
    let library = Library(stagingIn: .temporaryDirectory)
    defer { try? FileManager.default.removeItem(at: library.root) }
    let db = try Database(inMemory: true)
    let local = CloudLibrary(db: db, storage: library.root.appending(path: "Sync"), media: library.media)
    let engine = try CloudSync(library: local, transport: OpenCloud(connection))
    let catalog = try await engine.sync()
    XCTAssertTrue(catalog.local.isEmpty)
    let folder = try XCTUnwrap(catalog.remote.values.first { $0.title == "Ocean studies" })
    let deck = try XCTUnwrap(catalog.remote.values.first { $0.id.kind == .deck && $0.title == "Tides and currents" })
    let reference = try XCTUnwrap(catalog.remote.values.first { $0.id.kind == .bibliography && $0.title.hasPrefix("tidal") })
    for id in [folder.id, deck.id, reference.id] { try await engine.select(id) }
    let result = try await engine.sync()
    XCTAssertEqual(result.verified.count, 5)
    let book = try XCTUnwrap(db.allDocuments().first)
    XCTAssertEqual(book.title, "Tidal charts")
    XCTAssertEqual(book.folderId, folder.id.uuid)
    XCTAssertTrue(book.ownsPDF(book.filePath))
    XCTAssertEqual(PDFDocument(url: library.source(book))?.pageCount, 6)
    let cards = try db.cardsForTopic(id: XCTUnwrap(db.allTopics().first).id)
    XCTAssertEqual(Set(cards.map(\.id)), try db.reviewDeckMembers(deck.id.uuid))
    XCTAssertTrue(cards.contains { $0.notesText == "The Sun and Moon align" })
    XCTAssertEqual(try local.entries(at: local.bibliography(reference.id)).first?.title, "Tides and currents")
    let removed = try await engine.removeDownload(folder.id)
    XCTAssertTrue(try db.allDocuments().isEmpty)
    XCTAssertFalse(FileManager.default.fileExists(atPath: library.source(book).path))
    XCTAssertTrue(removed.remote.keys.contains(.book(book)))
    XCTAssertEqual(try db.reviewDeckMembers(deck.id.uuid).count, 2)
    try await engine.select(folder.id)
    _ = try await engine.sync()
    XCTAssertEqual(try db.allDocuments().first?.folderId, folder.id.uuid)
  }
}
#endif

extension StudyTests {
  @MainActor func testLectureKeysAndMapFocus() throws {
    let scene = try XCTUnwrap(UIApplication.shared.connectedScenes.compactMap { $0 as? UIWindowScene }.first)
    let previous = scene.keyWindow
    let window = UIWindow(windowScene: scene)
    defer { window.isHidden = true; previous?.makeKey() }
    let controller = UIViewController()
    window.rootViewController = controller
    window.makeKeyAndVisible()
    let player = LectureKeys.Host()
    var steps = [Double]()
    player.action = { steps.append($0) }
    controller.view.addSubview(player)
    let left = UIKeyCommand.inputLeftArrow, right = UIKeyCommand.inputRightArrow
    let inputs: [(String, UIKeyModifierFlags)] = [("j", []), ("k", []), ("l", []),
                                                   (left, []), (right, []), (left, .shift), (right, .shift)]
    for (input, flags) in inputs {
      let command = try XCTUnwrap(controller.keyCommands?.first {
        $0.input == input && $0.modifierFlags == flags && $0.wantsPriorityOverSystemBehavior
      })
      let action = try XCTUnwrap(command.action)
      XCTAssertTrue(UIApplication.shared.sendAction(action, to: window, from: command, for: nil))
    }
    XCTAssertEqual(steps, [-5, 0, 5, -5, 5, -15, 15])
    func enabled() -> Bool { controller.keyCommands?.contains { $0.input == "j" } ?? false }
    let field = UITextField()
    controller.view.addSubview(field)
    NotificationCenter.default.post(name: UITextField.textDidBeginEditingNotification, object: field)
    XCTAssertFalse(enabled())
    NotificationCenter.default.post(name: UITextField.textDidEndEditingNotification, object: field)
    XCTAssertTrue(enabled())
    let map = MapKeyView()
    map.action = { _ in }
    controller.view.addSubview(map)
    map.selectMap()
    XCTAssertFalse(enabled())
    map.leaveMap()
    XCTAssertTrue(enabled())
    player.removeFromSuperview()
    XCTAssertFalse(enabled())
  }
}
