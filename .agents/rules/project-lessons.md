# Project Lessons & Mandatory Engineering Rules

> [!IMPORTANT]
> **MANDATORY AGENT WORKFLOW RULE**:
> 1. **Before any coding, debugging, or refactoring**: Consult the lessons and traps in this file to avoid re-introducing documented regressions or fighting known framework pitfalls.
> 2. **Before concluding ANY task**: If the task involved diagnosing an unexpected bug, fixing broken behavior (such as blocked clicks, layout shifts, coordinate offsets, performance lag, or stuck cursors), or learning a non-obvious framework behavior (SwiftUI, AppKit, PDFKit, SQLite), **YOU MUST PROACTIVELY UPDATE THIS FILE** before declaring completion.
> 3. **Definition of Done**: Updating this file with verified traps and durable rules is part of the definition of done for non-trivial tasks. Do not wait for the user to ask or remind you.
> 4. **Mandatory Post-Implementation UI & App Testing**: Whenever you finish implementing, ALWAYS launch the app (`.build/arm64-apple-macosx/debug/MarginGraphApp`), interact with the application, click around, and test the functionality and UI yourself to verify everything is working properly before declaring completion. Never ask or rely on the user to test what you can verify yourself.
> 5. **Mandatory Pre-Commit Benchmark & Layout Tests**: Before every git commit, you MUST run and pass `testMandatoryBenchmarkDocumentOpenAndCardClickSpeed` (document open < 500ms, card click < 100ms) and `testMandatoryMindMapLayoutZeroOverlapsAndRootIgnored` (0 bounding box overlaps in mindmap layout, synthetic document root cards ignored). Commits are strictly prohibited if either test fails.

---

## Lesson Maintenance Protocol

### Mandatory Update Triggers
Add or refine a lesson whenever:
- **Root Cause Diagnosed**: Non-obvious failure cause was identified (e.g. event interception, coordinate shifts, view thrashing).
- **Framework Quirk Discovered**: An unexpected behavior in SwiftUI, AppKit, PDFKit, or SQLite was solved with a specific workaround.
- **Architectural Invariant Established**: A design decision was made that must be maintained across sessions to avoid regressions.
- **Tooling / Test Gotcha Encountered**: A specific build command, test isolation requirement, or setup step was learned.

### Entry Format
Structure each entry concisely with actionable rules:
- **Trap / Problem**: Concise description of symptom and root cause.
- **Rule / Invariant**: Concrete coding rule or pattern to prevent recurrence.

### What NOT to Add
- One-off temporary debugging states or scratch script paths.
- Secrets, credentials, or personal information.
- Unverified hypotheses or narrative conversation history.


## Architecture & Conventions
- SQLite Linkage: Targets link system `sqlite3` directly using `.linkedLibrary("sqlite3")` without third-party package dependencies.
- Test Isolation: Database unit tests should always initialize in-memory SQLite instances (`try Database(inMemory: true)`) to prevent filesystem pollution and test interference.
- Swift Concurrency: `Database` uses a recursive lock and `@unchecked Sendable` for serialized access. Hold the lock across the entire transaction so operations on another thread cannot join it. Get user input before acquiring the transaction lock.

### iOS app icon packaging

Xcode can build without an icon when the target names AppIcon but
omits the asset catalog from Copy Bundle Resources. Keep the opaque
1024-pixel source in the app target's catalog. Test the installed
bundle's primary icon and check the MarginGraph Home Screen tile on
both device families. The separate UI test runner has its own icon.

For macOS, generate MarginGraph.icns from the same full-bleed artwork
with scripts/make-mac-icon.swift. Apply the Dock inset only during Mac
packaging. Set CFBundleIconFile and copy the resource before signing
the bundle so the signature covers the final icon.

After an in-place Mac update, Launchpad, NSWorkspace.icon(forFile:)
and NSRunningApplication.icon can all show the new artwork while the
running Dock tile still shows the previous design. Set the application
icon from the bundled CFBundleIconFile when activating the window.
Leave the system default alone for unbundled SwiftPM launches. Check
the running Dock tile separately from the on-disk icon.

## SwiftUI Layout & Hit-Testing Traps
- **Never use `.position(x:y:)` for floating overlays or draggable controls in a `ZStack`**:
  In SwiftUI, `.position(x:y:)` silently expands the view's layout container to the **entire proposed parent frame** (full window width and height). If that view has gestures (`DragGesture`, `.simultaneousGesture`), hover handlers (`.onHover`), or a high `zIndex`, it forms an invisible full-window hit-test shield that intercepts all mouse clicks, scroll events, card selections, and tooltips across the app. Always use explicitly sized `.frame(width: w, height: h)` and `.offset(x: ..., y: ...)` instead.
- **Anchor overlay `ZStack` containers to `.topLeading`**:
  In SwiftUI, `ZStack(alignment: .leading)` defaults vertical alignment to `.center` (`totalHeight / 2`), and `ZStack(alignment: .trailing)` defaults horizontal alignment to `totalWidth`. Adding offsets like `y: totalHeight * 0.74` inside `.leading` pushes the element to `1.24 * totalHeight`, moving it completely off-screen below the window. Standardize multi-layer coordinate overlays on `ZStack(alignment: .topLeading)` so that `(0, 0)` is top-left and all offsets are strictly deterministic.
- **Bound canvas interaction to the visible viewport**:
  - **Trap**: `.clipped()` hides panned cards visually while leaving them eligible for pointer hits outside the canvas. An invisible card above the mind map intercepted the search bar's Close button and moved both panes to that card.
  - **Rule**: Add `.contentShape(.interaction, Rectangle())` to the viewport-sized canvas stack alongside clipping. Verify adjacent controls with actual pointer clicks. Accessibility activation alone bypasses the overlap.

## Performance & View Thrashing
- **Decouple high-frequency gestures from heavy AppKit / PDFKit views**:
  Continuously updating geometry state controlling an AppKit `PDFView` or large MindMap canvas inside `DragGesture.onChanged` forces continuous subview re-layout, page break recalculations, and tile rasterizations up to 120 times/second, causing severe lag and hangs. Always decouple transient drag state:
  - Track a lightweight indicator (e.g. `liveDividerX`, split pill, and guide line) during drag.
  - Keep heavy views at their last committed width during active motion.
  - Debounce the layout commit (e.g. 100ms pause) or commit strictly upon `onEnded`.

## AppKit Cursor & Window Management
- **Explicitly reset cursors in `onEnded` and `onDisappear`**:
  During active mouse dragging, SwiftUI/AppKit hover exit events are dropped if the cursor leaves the view boundary before mouse-up, leaving cursors permanently stuck as `resizeLeftRight`. Always explicitly restore `NSCursor.arrow.set()` and refresh `NSApp.keyWindow?.resetCursorRects()` in `DragGesture.onEnded` and view `.onDisappear`.
- **Render toolbar tooltips outside scrolling groups**
  A horizontal SwiftUI `ScrollView` clips a button's tooltip below the row even with a high `zIndex`. Pass the hovered button's bounds up with an anchor preference. Resolve it in the surrounding toolbar's non-interactive overlay and clamp the label to that pane. Keep the scroll view clipped so scrolled tools cannot cover fixed controls. Verify the rendered label on the row below the toolbar as well as its horizontal bounds.
- **Dynamic Boundary Clamping for Tooltips & Popovers**:
  Floating tooltips and popovers positioned relative to edge-aligned buttons can bleed past window edges. Always clamp tooltip offsets using `min(max(minPadding, rawX), totalWidth - tooltipWidth - minPadding)`.

## MarginNote Package (.marginpkg) Import & Conflict Resolution
- **`.marginpkg` Archive & CoreData Structure**:
  `.marginpkg` files are PKZip archives containing document files (`.pdf`) and an SQLite database (`.marginnotes`). In `.marginpkg` files, the `ZBOOK` table is frequently empty (0 rows) while `ZBOOKCONFIG` contains the book's metadata (`ZTITLE`, `ZMD5`, and `ZMD5LONG`). The importer must check `ZBOOKCONFIG` to obtain `ZMD5LONG`, which matches `ZBOOKMD5` in `ZBOOKNOTE` and `ZLOCALBOOKMD5` in `ZTOPIC`.
- **Document Staging & Persistence**:
  Extracted documents from `.marginpkg` must be staged into persistent application storage (`~/Library/Application Support/MarginGraph/Documents/`) rather than temporary directories so they remain accessible across app launches.
- **Native Conflict Resolution Flow**:
  When an incoming topic title matches an existing topic (case-insensitive trimmed), present an `NSAlert` modal with `Merge`, `Replace`, and `Cancel` (with Escape bound to cancel). `Merge` preserves the existing topic ID and appends new document MD5s and re-parents cards; `Replace` deletes old topic cards/links and inserts new ones; `Cancel` aborts with zero database mutations.
- **Document ID Collision & Replacement Bug**:
  In MarginNote SQLite exports, every package starts its row IDs at `Z_PK = 1`. If document IDs are derived from `stableUUID(Z_PK)`, every imported package produces the exact same document UUID (`stableUUID("1")`). Under `INSERT OR REPLACE INTO documents`, importing a new document silently overwrites previous documents with the same ID, capping the shelf count (e.g. at 3) and replacing previous books. Always generate document IDs using `Document.stableUUID(md5)` (derived from the unique content hash). In `Database.insertDocument`, prevent ID collisions from replacing distinct documents with different MD5s, and run `repairDocumentIDs()` on initialization.
- **Sidecar `.pdf.md5` and Document Library Synchronization**:
  MarginNote stores its 64-character SHA-256 book hash in `ZMD5LONG` and sidecars it as `<path>.pdf.md5`. `PDFDocumentManager` and the importer must always check for this sidecar before hashing raw bytes. Implement automatic startup synchronization (`syncAvailableDocuments()`) to discover documents from both MarginNote sandboxes and Application Support, repair moved file paths, and ensure all library documents appear on the shelf.
- **Startup Performance & Avoid Synchronous Full Re-Imports**:
  - Main thread startup in `AppModel.init()` must be sub-100ms.
  - The condition in `autoImportLiveMarginNoteIfEmpty()` must strictly guard on `existingTopics.isEmpty || totalCards == 0`. Never check transient or easily invalidated conditions (like document counts or empty file paths) for triggering auto-import, or else every app launch will synchronously re-parse 400+ topics and 4,000+ cards on the main thread, locking the UI for 10-15 seconds.
  - In `syncAvailableDocuments()`, always check if a document's MD5 is already registered and points to an existing file before creating a `PDFKit.PDFDocument` instance. Re-parsing PDF files on every startup destroys app launch performance.
- **MarginNote iCloud Phantom Book Overwrite & Multi-Book Topics**:
  - In full MarginNote library databases (`MarginNotes.sqlite`), `ZBOOKCONFIG` contains hundreds of iCloud placeholder records without physical file paths (`filePath = ""`). Only inspect `ZBOOKCONFIG` when `ZBOOK` has 0 rows (e.g. single-book `.marginpkg` files).
  - Never allow documents with empty `filePath` to be inserted or to overwrite valid documents in SQLite (`insertDocument`).
  - Never assign the full library document list to a topic's `bookMD5List`. Parse `ZLOCALBOOKMD5` (splitting on `"|"` to support multi-book topics), or harvest `bookMD5` from the topic's cards.
- **In-Memory SQLite Unit Tests vs Filesystem Existence Checks**:
  - Core database query methods (e.g. `documentsForTopic`) and in-memory databases (`Database.isInMemory`) must never reject mock documents purely because `FileManager.default.fileExists(atPath: $0.filePath)` is false. In unit tests, mock documents use synthetic paths (e.g. `/tmp/one.pdf`) which do not exist on disk.
  - Filter on `!$0.filePath.isEmpty` and prioritize files that exist on disk using `.sorted { (fileExists($0) ? 1 : 0) > (fileExists($1) ? 1 : 0) }`, preserving test isolation while maintaining robustness in production.
- **Document Deduplication by Physical File Path (`filePath`)**:
  - A physical file on disk represents exactly one document in the library. If multiple records are created (e.g. one with raw fallback MD5 and one with MarginNote's official SHA-256 hash), `insertDocument` and `syncAvailableDocuments` must detect matching non-empty `filePath` values, select the authoritative document (prioritizing records with cards / 64-char hashes), migrate cards and topics, delete stale duplicate rows, and write the winning MD5 to `<filePath>.md5`.
- **SQL Parameterization & Single Quote Escaping**:
  - Never interpolate unescaped strings directly into SQL queries (e.g. `DELETE FROM documents WHERE file_path = '\(doc.filePath)'`). File titles such as *Save the Cat! The Last Book on Screenwriting You'll Ever Need* contain single quotes (`'`) which break query syntax (`near "ll": syntax error`). Always use parameterized statements (`withStatement` with `sqlite3_bind_text`).
- **SQLite Concurrency & Busy Timeout**:
  - Always configure `PRAGMA busy_timeout = 5000;` and `PRAGMA journal_mode = WAL;` (for disk databases) on SQLite initialization. Without a busy timeout, any transient concurrent access or background test run will immediately fail with `sqlite("database is locked")`.
- **Preventing $O(N^2)$ Query Loops in Maintenance Passes**:
  - When cleaning up or auditing topics in database sync routines, never query SQLite inside nested loops (e.g. calling `cardsForTopic` inside a topic comparison loop across 400+ topics, resulting in ~190,000 queries). Instead, fetch aggregated counts upfront (e.g. `cardCountsByTopic()`) in a single query and perform comparisons in memory.

## View State Persistence Across Workspace Collapses & Mode Transitions
- **Remember explicit view mode selections across Document and Study**
  - Save the shared `NotebookViewMode` when the user chooses a mode through
    a menu, shortcut or pane control. Read the preference once on entry.
    Observing the rendered layout would save temporary fallbacks from
    rotation, a missing attachment or navigation to a specific source.
  - On mobile, both Split and MindMap Only use the Map pane. Restore its
    wide and narrow visibility flags as well as its content.

- **Mac Document Only toolbar**
  - Keep Back and Restore Split View in the existing toolbar, outside the
    tools scroller, so revealing navigation does not add another row.

- **Document Only controls and PDF gestures**
  - **Trap** A tap recognizer over the workspace can intercept PDF selection,
    highlights, and toolbar actions. Resizing the page after the first click
    of a double-click moves the word under the pointer.
  - **Rule** Keep the PDF surface mounted. Toggle the header, tools and tabs
    together from the existing unhandled page tap. On Mac defer the click
    through the double-click interval and cancel it on the next mouse-down,
    document change or mode exit. On mobile use the resolved pane layout,
    including automatic document-only windows, and anchor View Mode to
    the visible pane. Verify a scroll and a return from each view mode.

- **Never unmount heavy views (`InteractivePDFView`, `MindMapCanvasView`) across workspace layout modes**:
  Conditionally switching view branches with `switch model.workspaceMode` (`case .readerOnly: ... case .mindMapOnly: ...`) destroys the unmounted pane and tears down its AppKit/SwiftUI hierarchy. Upon restoring split view, the pane is recreated from scratch, wiping out the user's scroll location, page index in PDF, and pan/zoom coordinates in MindMap. Keep both panes mounted simultaneously in a unified `ZStack(alignment: .topLeading)` layout:
  - When collapsing to `.readerOnly`: keep `mindMapPane` mounted but offset off-screen (e.g. `x = -mindMapWidth - 100`) with `.opacity(0).allowsHitTesting(false)`.
  - When collapsing to `.mindMapOnly`: keep `pdfPane` mounted but offset off-screen (e.g. `x = totalWidth + 100`) with `.opacity(0).allowsHitTesting(false)`.
  - Save `savedSplitPDFWidth` before changing mode and restore it upon clicking the edge restore handles or toolbar button.
- **Guard Viewport Fitting on Reappearance**:
  In canvas views like `MindMapCanvasView`, guard `viewport.zoomToFit(...)` with a state flag (`hasInitialFitted`) so it only runs once per topic load, and never resets zoom/pan during window resizing or layout collapse/restore transitions. Similarly, ignore zero-size dimensions (`guard size.width > 20 && size.height > 20`) in `.onChange(of: proxy.size)` to prevent zero-width collapses from corrupting canvas viewport calculations.
- **Persist PDF Read Position Across Components & Containers**:
  Bind `currentPageIndex` to application model state (`documentCurrentPage: [String: Int]`) via `onPageChanged`. Upon initializing `InteractivePDFView` (`makeNSView`), if `currentPageIndex > 0`, explicitly call `view.go(to: page)` so the document instantly restores its last read position even if recreated.
- **Mutual Exclusion for Dedicated Toolbars**:
  When multiple inspection toolbars exist (e.g. PDF popover toolbar vs MindMap card toolbar), guard visibility strictly by ownership (`activeToolbarOwner`). When a note card is clicked in MindMap, set `activeToolbarOwner = .mindMap` and guard `InteractivePDFView.updateToolbarPosition()` with `guard activeToolbarOwner == .pdf else { hideToolbar(); return }` to prevent the PDF popover from inadvertently showing.
- **SwiftUI `ZStack` Intrinsic Sizing & Centering Trap with `.offset(...)`**:
  In SwiftUI, `.offset(x:y:)` only affects drawing position and does NOT update a view's layout footprint. A `ZStack` calculates its layout frame from the union of its children's un-offset frames. If a `ZStack` containing offset children is given `.frame(maxWidth: .infinity, maxHeight: .infinity)` (which defaults to `.center` alignment), SwiftUI will center the un-offset `ZStack` inside the parent window.
  For example, in a 1024px window with two 512px panes where the second pane is offset by 512px, the `ZStack`'s intrinsic layout width is only 512px. Centering that 512px box in a 1024px window shifts the entire workspace right by `(1024 - 512) / 2 = 256px`, leaving a massive 256px blank column of window background on the left and pushing the right 256px off-screen.
  **Rule**: When using `.offset` to position sibling panes inside a `ZStack`, always pin the `ZStack` container explicitly using `.frame(width: totalWidth, height: totalHeight, alignment: .topLeading).clipped()`.
- **TreeLayout Card Sibling & Child Insertion Ordering**:
  When inserting a new note card (`createSiblingCard` or `createChildCard`), if `mindPos` is `nil`, `TreeLayout.cardOrder` treats `nil` as `.greatestFiniteMagnitude` compared to existing cards (imported from MarginNote) that have valid `mindPos.y` values. As a result, the new card is sorted to the very bottom of the entire notebook or subtree, thousands of pixels away from the clicked card, appearing as if no card was created.
  **Rule**: When creating a sibling or child, look up adjacent siblings using `TreeLayout.cardOrder`, interpolate `mindPos.y` (e.g. `(sibling.mindPos.y + nextSibling.mindPos.y) / 2` or `sibling.mindPos.y + 100`), and interpolate `createdAt`. In `MindMapCanvasView.onChange(of: cards)`, automatically re-center `viewport.center(on: frame)` when `selectedCardID` matches a newly inserted card.
- **SwiftUI Label Truncation in Floating Toolbars**:
  In floating toolbars with multiple buttons and color swatches, SwiftUI may greedily truncate text labels (e.g. displaying `"Sib..."` instead of `"Sibling"`) if the toolbar frame width is constrained.
  **Rule**: Always apply `.fixedSize(horizontal: true, vertical: false)` to button text labels in floating toolbars, and size the toolbar frame with adequate width buffer (e.g. 380px) to prevent truncation.

- **Unified Top Toolbar Height Across Split Panes**:
  - **Trap**: Relying on vertical padding (`.padding(.vertical, 7)`) for top toolbars across sibling panes (e.g. Outline Sidebar, MindMap View, and PDF View). Sibling view hierarchies often contain buttons or controls of different intrinsic heights (e.g. 32pt in MindMap header vs 28pt in PDF toolbar vs 24pt in search bar). Symmetric vertical padding results in mismatched total bar heights (e.g. 46pt vs 42pt), breaking horizontal alignment of bottom separator lines across the divider.
  - **Rule**: Standardize top toolbars to an explicit shared height constant (`MarginNoteTheme.topToolbarHeight: CGFloat = 44.0`) with identical bottom overlay separator lines (`Rectangle().frame(height: 0.5).foregroundStyle(MarginNoteTheme.separatorColor), alignment: .bottom`) so all headers align into an unbroken horizontal line across the entire window.

- **Co-Updating Document & Study Recency vs Isolated Review Deck Recency**:
  - **Trap**: Leaving view recency updates uncoordinated or tangled. Opening a document did not touch its study notebook (or vice-versa), so the default "Recent" sort left related items detached or stale. Tangling deck reviews with study notebook timestamps would cause reviewing flashcards to reshuffle the Study notebook page.
  - **Rule**:
    1. **Document & Study Synchronization**: When opening a document or switching documents in reader/workspace, touch both `document.lastVisited` and `matchingTopic.updatedAt` to `Date()`. Similarly, when opening a notebook for study, touch `topic.updatedAt` and all associated documents' `lastVisited` to `Date()`. This ensures that recently viewed documents and notebooks always sort to the top together.
    2. **Isolated Review Deck Recency**: Track review deck recency independently via a dedicated `deck_reviews` table storing `last_reviewed` timestamps. In `ReviewDecksView`, sorting by "Recent" strictly checks `lastReviewed`, moving reviewed decks to first place without perturbing the Document or Study notebook sort orders.

## Inline Canvas Text Editing & Gesture Disambiguation
- **Disambiguating Single Tap vs Double Tap on Canvas**:
  In SwiftUI on macOS, attaching both `.onTapGesture(count: 2)` and `.onTapGesture(count: 1)` to the same view without explicit exclusion causes the single-tap gesture to fire immediately on the first click of a double-click sequence, creating a race condition where single-tap deselects or commits state right as double-tap creates a note.
  **Rule**: Use `SpatialTapGesture(count: 2, coordinateSpace: .named(...)).exclusively(before: SpatialTapGesture(count: 1, coordinateSpace: .named(...)))` so the system waits for the double-click timeout before recognizing single tap, guaranteeing mutual exclusion.
- **Preventing Canvas Shortcut Interception During Inline Text Editing**:
  When canvas-level keypress modifiers (`.onKeyPress(.return)`, `.onKeyPress(.tab)`, `.onKeyPress(.delete)`, `.onKeyPress(.space)`) are active, typing inside an embedded text field (like an inline title editor) will trigger canvas shortcuts (e.g. creating siblings, deleting cards, or opening modals) while typing unless guarded.
  **Rule**: Always pass an `isEditingTitle: Bool` flag to keyboard handler modifiers and check `guard !isEditingTitle else { return .ignored }` before handling any canvas key commands. In the `NSViewRepresentable` text field delegate (`doCommandBy selector`), consume Return (`insertNewline`) and Tab (`insertTab`) to commit edits and return `true` so AppKit marks the command handled.
- **Decoupling Title Double-Click from Card Body Double-Click**:
  In mindmap cards, double-clicking the title area should trigger inline title editing directly on the canvas without showing a popup window, whereas double-clicking the excerpt or note body should open the full inspector / edit sheet.
  **Rule**: Separate tap gesture zones inside `CardNodeView`: place `.onTapGesture(count: 2) { onStartEditTitle?() }` on the accent header HStack, and place `.onTapGesture(count: 2) { onEdit?() }` on the body excerpt VStack.
- **AppKit `NSViewRepresentable` Text Field Focus & State Guarding**:
  1. `NSTextField` created dynamically in SwiftUI may not yet have its `window` attached during `makeNSView`. Claim first responder in both `makeNSView` (`DispatchQueue.main.async`) and `viewDidMoveToWindow` via `self.window?.makeFirstResponder(self)` followed by `self.selectText(nil)`.
  2. In `updateNSView`, never mutate `nsView.stringValue = text` if `nsView.currentEditor() != nil`. When `currentEditor() != nil`, the user is actively typing in the field editor; resetting `stringValue` causes cursor jumps and disrupts input.
  3. Reset `context.coordinator.hasCommitted = false` in `updateNSView` when `currentEditor() == nil` to ensure reused text field coordinators properly commit subsequent edits.

- **Free Note Canvas Placement vs Auto-Layout Packing**:
  - **Trap**: `TreeLayout.layout` unconditionally packed every root card at `(columnStartX = 40, nextY)` in column 1, ignoring `card.mindPos`. When double-clicking or right-clicking on empty canvas at `(x, y)`, the note was created in the database at `(x, y)`, but the layout engine immediately snapped it to column 1 at `(40, y)`.
  - **Rule**: In `TreeLayout.layout`, partition root cards into `anchoredRoots` (free notes: `groupNoteId == nil && bookMD5 == nil && startPage == nil && mindPos != nil`) and `autoRoots`. Place anchored roots directly at `origin: card.mindPos!`, with any child branches emerging to their right (`placeAnchored`), leaving column 1 packing exclusively for document excerpt auto-roots.

- **Container `DragGesture` Swallowing Child Double-Click & Text Selection**:
  - **Trap**: Attaching `DragGesture` without `minimumDistance` to the outer card container captures mouse-down immediately, canceling child double-click gestures (`TapGesture(count: 2)`) and hijacking text selection inside `NSTextField`. Handling `distance <= 3` inside `onEnded` to simulate tap fires on the first click and destroys multi-click sequences.
  - **Rule**: Always specify `DragGesture(minimumDistance: 4, ...)`. Never handle `distance <= 3` inside `onEnded` when child views have their own tap gestures. Furthermore, completely disable the container drag gesture during inline editing using `.gesture(nodeDrag(...), including: isEditingTitle ? .none : .all)`, and disable header tap gestures with `including: isEditingTitle ? .none : .all`.

- **AppKit Cursor Rects in Overlay Views over `PDFView`**:
  - **Trap**: `PDFView` registers a full-view I-beam cursor rect on its internal document view. Subviews hosted in `NSHostingView` don't register cursor rects by default, so AppKit falls back to the parent `PDFView`'s I-beam cursor even when hovering over toolbar buttons.
  - **Rule**: Subclass `NSHostingView` as `ToolbarHostingView`, override `resetCursorRects()` to `discardCursorRects(); addCursorRect(bounds, cursor: .arrow)`, and add an `NSTrackingArea` with `[.mouseEnteredAndExited, .cursorUpdate, .activeInKeyWindow, .inVisibleRect]`. In SwiftUI, apply `.onHover { hovering in if hovering { NSCursor.pointingHand.set() } else { NSCursor.arrow.set() } }` for button hover feedback.

- **MarginNote 3 Branch Collapse/Expand Connector Button Design**:
  - **Trap**: Placing chevron collapse/expand buttons inside the card header violates MarginNote design parity and clutters the title bar.
  - **Rule**: Render branch collapse/expand buttons directly on the outgoing connector line at `(frame.maxX + 14, frame.midY)` as a circular 15pt white badge with accent stroke and inner `⊖` (expanded) or `⊕` (collapsed). Draw a short horizontal stem for folded nodes from `(parent.maxX, parent.midY)` to `(parent.maxX + 14, parent.midY)` to connect the card to the toggle button.

- **Guard Viewport Centering: Selection vs Explicit Card Moves**:
  - **Trap**: Applying a blanket rule: either centering unconditionally on every selection click (which causes jarring viewport jumps during ordinary reading), OR guarding all centering behind `!viewRect.insetBy(dx: 40, dy: 40).contains(screenRect)` (which prevents moved cards from centering if the destination is still within the visible screen, leaving the moved card at the edge and disorienting the user).
  - **Rule**: Distinguish card selection clicks from explicit card movements:
    1. **Selection clicks (`onChange(of: selectedCardID)`)**: Guard with `!viewRect.insetBy(dx: 40, dy: 40).contains(screenRect)` so selecting already visible cards does not jerk the canvas.
    2. **Explicit Card Moves (`nodeDrag.onEnded` or `onChange(of: cards)` with `didMove` / `cardIDToCenter`)**: Smoothly center on the card (`withAnimation(.easeInOut(duration: 0.25)) { viewport.center(on: frame) }`). This ensures that after dragging a card to a new column grid slot, reparenting, or performing undo/redo, the moved card is reliably centered in the viewport.

- **SwiftUI `TextField` vs `NSViewRepresentable` `NSTextField` for Inline Canvas Editing**:
  - **Trap**: Using `NSViewRepresentable` wrapping `NSTextField` for in-place inline editing in a SwiftUI canvas/card view causes instant dismissal: AppKit fires `controlTextDidEndEditing` (with `NSOtherTextMovement` / blur) during view mounting, initial responder negotiation, or parent layout shifts (such as docked action bar appearance changing card height). Calling `onCommit()` inside `controlTextDidEndEditing` immediately clears editing state (`editingCardTitleID = nil`) before the user can type a single character.
  - **Rule**: Use a native SwiftUI `TextField` with `@FocusState` for inline editing. Set `isFocused = true` on appear, commit via `.onSubmit`, cancel via `.onExitCommand`, and blur-save via `.onDisappear` guarded with a `hasCommitted` boolean flag. In `onStartEditTitle`, avoid redundant card selection state mutations if the card is already selected.

- **`HStack` Compression and Text Collisions from `minWidth` on Button Hit Targets**:
  - **Trap**: Adding `.frame(minWidth: 26)` to a general button hit target modifier inside an `HStack` informs SwiftUI that the button layout frame can be compressed down to 26pt. If inner text labels have `.fixedSize(horizontal: true, vertical: false)` (such as `"Add to comments"`, `"As title"`, `"Merge"`), the text renders at full intrinsic width (e.g. 110pt) while adjacent buttons are placed based on the 26pt frame, causing severe text bleeding and overlapping collisions (`As titleAdd to commentsMerge`).
  - **Rule**: Only apply `minWidth: 26` to small icon-only buttons (e.g. `trash`, `tag`, `sparkles`). Text buttons must use intrinsic width without `minWidth: 26` (only `minHeight: 28`). Keep button labels concise (e.g. `"Add note"` instead of `"Add to comments"`), eliminate redundant text buttons when an icon already represents the action (e.g. removing duplicate `"Research"` text when sparkles icon is present), and ensure floating toolbar frames are sized with adequate buffer.

- **Multi-Line Inline Title Editing with `axis: .vertical`**:
  - **Trap**: Using a single-line `TextField` for inline title editing collapses multi-line titles into a cramped 20pt single-line horizontal scroller, concealing all text beyond the first line and disrupting the card's natural vertical layout.
  - **Rule**: Use `TextField(placeholder, text: $draftText, axis: .vertical)` with `.fixedSize(horizontal: false, vertical: true)` and `.lineLimit(1...15)` matching the non-editing `Text(card.title)`. In `CardNodeView`, assign `.fixedSize(horizontal: false, vertical: true)` and `.frame(maxWidth: .infinity, alignment: .topLeading)` so the editing field preserves the card's natural multi-line layout and line wrapping. Bind `Return` via `.onKeyPress(phases: .down)` to commit the title on plain Return, while allowing `Shift+Return` or `Option+Return` (`.ignored`) to insert newlines.

- **`DragGesture` Hijacking Text Selection in Inline Text Fields**:
  - **Trap**: When a text field is mounted inside a canvas view where background views (e.g. `grid`) or surrounding cards have `DragGesture(minimumDistance: ...)`: clicking and dragging the mouse across text to select characters triggers the background or sibling `DragGesture` after moving just 2-4 points. This causes canvas panning or node movement and aborts mouse tracking in the underlying AppKit field editor (`NSTextView`), completely preventing mouse text selection, copying, and deletion.
  - **Rule**: Whenever title editing is active (`editingCardTitleID != nil`):
    1. Disable background canvas panning: `grid.gesture(panGesture, including: editingCardTitleID == nil ? .all : .none)`.
    2. Disable node dragging on all cards: `nodeDrag(..., including: editingCardTitleID == nil ? .all : .none)`.
    3. Elevate the editing card's `zIndex` to `100` (`isBeingDragged || editingCardTitleID == card.id ? 100 : ...`) so it is always above all other canvas elements.
    4. Remove any `.contentShape(Rectangle())` and `.gesture(...)` on the title header during editing so mouse events pass cleanly to the text field.

- **SwiftUI `CommandGroup(replacing: .undoRedo)` Disabling and Hijacking Active Text Field `UndoManager`**:
  - **Trap**: Replacing `.undoRedo` in SwiftUI with `Button("Undo") { model.undo() }.disabled(!model.canUndo)` hardcodes the undo action to the application's document/database undo stack and binds the enabled state to `model.canUndo`. When a user types in an inline text field (e.g. `InlineTitleEditorView`), `model.canUndo` is `false` (no database action has been committed). macOS intercepts `Command+Z` at the main menu level and swallows the keystroke with an alert beep because the menu item is disabled. Even if enabled, it calls `model.undo()` instead of undoing the typed text in the active `NSTextView`'s `NSCellUndoManager`.
  - **Rule**: In `CommandGroup(replacing: .undoRedo)`, do not statically disable the buttons with `!model.canUndo`. Instead, dynamically inspect `firstResponder` at invocation time:
    ```swift
    Button("Undo") {
        let responder = NSApp.keyWindow?.firstResponder ?? NSApp.mainWindow?.firstResponder
        if let editor = responder as? NSTextView,
           let um = editor.undoManager,
           um !== model.undoManager,
           um.canUndo {
            um.undo()
            editor.didChangeText()
        } else if model.canUndo {
            model.undo()
        }
    }
    .keyboardShortcut("z", modifiers: .command)
    ```
    Apply symmetric handling for `Redo` with `[.command, .shift]`. In the inline editor view itself, also intercept `Command+Z` and `Command+Shift+Z` in `.onKeyPress(phases: .down)` as an extra defense-in-depth layer.

- **`NSTextView.undoManager.undo()` Text Binding Synchronization**:
  - **Trap**: When invoking `editor.undoManager?.undo()` programmatically, `NSTextView` updates its internal text storage, but does not automatically emit text change notifications to its delegate / SwiftUI until `editor.didChangeText()` is explicitly called. Without `didChangeText()`, SwiftUI's `@State draftText` retains the pre-undo string, causing subsequent commits (`commit()`) to re-save the old text.
  - **Rule**: Always call `editor.didChangeText()` immediately following `undoManager?.undo()` or `undoManager?.redo()`, and in `commit()`, read `(NSApp.keyWindow?.firstResponder as? NSTextView)?.string ?? draftText` to ensure the committed value is guaranteed fresh.

- **Text Selection Highlight & Card Header Editing Styling (MarginNote 3 Aligned)**:
  - **Trap**: Replacing the entire card header background with a solid opaque gray during title editing obscures the card's original color completely from edge to edge. Conversely, omitting any editing indicator makes it hard to distinguish which note is being edited.
  - **Rule**:
    1. Retain the card's original accent color on the header (`header.background(cardColors.accent)`).
    2. Place a tight, translucent rounded box around the editing text field (`InlineTitleEditorView`):
       ```swift
       InlineTitleEditorView(...)
           .padding(.horizontal, 4)
           .padding(.vertical, 2.5)
           .background(
               RoundedRectangle(cornerRadius: 3.5)
                   .fill(Color(white: 0.94).opacity(0.55))
           )
       ```
       Balance leading padding (`isEditingTitle ? 5 : 9`) so the text does not jump when toggling edit mode, while leaving the card's original pastel color visible on all edges.
    3. Configure the underlying `NSTextView`'s `selectedTextAttributes` with:
       ```swift
       let darkBlue = NSColor(srgbRed: 55/255.0, green: 88/255.0, blue: 127/255.0, alpha: 1.0)
       editor.selectedTextAttributes = [
           .backgroundColor: darkBlue,
           .foregroundColor: NSColor.white
       ]
       editor.insertionPointColor = darkBlue
       ```
    4. In `applySelectionStyle()`, resolve `firstResponder` by checking `NSApp.keyWindow?.firstResponder ?? NSApp.mainWindow?.firstResponder ?? NSApp.windows.compactMap({ $0.firstResponder as? NSTextView }).first` to ensure reliable execution in headless / unit test runs where `keyWindow` is not active.

- **SwiftUI `HStack` Greedy `Spacer` vs Text Field Wrapping Before Trailing Controls**:
  - **Trap**: Placing a `Spacer(minLength: 4)` between a multi-line `TextField` (`.frame(maxWidth: .infinity)`) and a trailing button (e.g. `Image(systemName: "chevron.right")`) in an `HStack` causes SwiftUI's layout solver to divide remaining width between the flexible text field and the expanding spacer. This steals 40-50pt of width from the text field, causing multi-line titles to wrap unnaturally early and leaving an excessive gap before the chevron.
  - **Rule**: Eliminate the `Spacer` completely. Set `HStack(alignment: .top, spacing: 3)`, apply `.frame(maxWidth: .infinity, alignment: .topLeading)` to both editing and non-editing title views, and set trailing padding to `6pt`. The title text will naturally fill all available horizontal space and wrap cleanly just 3pt to the left of the `>` chevron button, matching MarginNote 3 layout.

- **Split Divider Line Slicing Floating Toolbars Across View Panes**:
  - **Trap**: In multi-pane split workspaces, giving the split divider line an elevated `zIndex` (e.g. `150`) while child pane containers (`mindMapPane`, `pdfPane`) remain at default `zIndex(0)` causes the separator line to render *above* all pane content. When a floating popover (such as the PDF highlight toolbar `PDFPopoverToolbarView`) overflows the pane boundary (e.g. when the PDF pane is narrower than the toolbar width), the vertical divider line slices right through the middle of the toolbar.
  - **Rule**: Elevate the pane that owns the active toolbar above the separator line:
    ```swift
    pdfPane.zIndex((model.activeToolbarOwner == .pdf && !isDraggingSplitDivider) ? 250 : 0)
    mindMapPane.zIndex((model.activeToolbarOwner == .mindMap && !isDraggingSplitDivider) ? 250 : 0)
    ```
    Keep the split divider line at `zIndex(150)`, the draggable split divider pill at `zIndex(300)`, and the live drag indicator line at `zIndex(350)`. Floating toolbars will render seamlessly across pane boundaries without being severed by the separator line.

## Card Decks, MindMap Hierarchy & SRS Review Persistence
- **Decoupled Custom Card Decks vs Topic Study Sets**:
  - **Trap**: In an SRS-driven mindmap application, flashcards can be reviewed either by full study set/topic or organized into dedicated custom card decks (e.g. for exam prep or specific themes). If custom decks are modeled as synthetic `Topic` records or tied to single topics, cards cannot be collected across topics, notes cannot belong to multiple decks, and deleting a deck risks deleting topic cards.
  - **Rule**:
    1. Implement a clean join schema: `card_decks(id, title, created_at, updated_at)` and `deck_cards(deck_id, card_id, created_at, PRIMARY KEY(deck_id, card_id))` with cascading foreign keys to `cards(id)` and `card_decks(id)`.
    2. When adding cards to a deck, ensure an initial `ReviewItem(cardId: cardId, dueDate: Date())` is upserted into `review_items` if not already present, ensuring cards are immediately due for review in the SRS engine.
    3. For recursive mindmap branch addition, compute subtrees using BFS/queue traversing `groupNoteId` (`NoteCard.allDescendants(of:in:)`).
    4. Unify review presentation: Distinguish custom decks from topic sets via `ReviewDeckItem(id, title, dueCount, totalCount, topicId, deckId)`. When launching review for a custom deck, query `cardsForDeck` and `dueCardsForDeck`, populate `activeReviewCards`, and discover matching source documents from `cards.bookMD5` so PDF jump-back remains fully functional.

- **Filter Empty (0-Card) Decks from Review Grid**:
  - **Trap**: Populating review deck items for all topics and custom decks unconditionally floods the Review view with 0-card empty decks (e.g. dozens of imported book documents or topics without note cards), cluttering the UI and confusing the user.
  - **Rule**: Guard `total > 0` in both custom deck and topic study set loops in `reloadLibrary()`. Decks with 0 cards must never appear in the Review grid. When no decks have cards, display the clean empty state with icon `rectangle.stack.badge.play`.

- **MindMap Drag Snapping & Anchored Roots vs Imported Linear Outlines**:
  - **Trap 1**: Calling `insertNearNearestLocation` on drag drop searched for the closest card and synchronously looped over all siblings calling `onMove(c.id, CGPoint(x: 0, y: idx * 100))`. Each `onMove` triggered `reloadStudySet()`, executing multiple SQLite roundtrips and full tree layout recomputations on the main thread, causing severe multi-second UI hangs and random relocations.
  - **Trap 2**: In `TreeLayout`, cards imported from MarginNote have `mindPos = (0.0, y)` representing outline list indices. If all root cards with `mindPos != nil` are treated as anchored roots, large imported topics (e.g. 600+ cards) collapse into a single vertical column 68,000pt tall (`aspect < 0.01`). Conversely, excluding all cards with `bookMD5 != nil` or `startPage != nil` causes user-moved PDF excerpt cards to discard their dropped positions and jump into auto-column coordinates.
  - **Rule**:
    1. Distinguish user-moved / user-placed cards by requiring `pos.x > 0 || (card.bookMD5 == nil && card.startPage == nil)` for anchored roots in `TreeLayout`. Imported linear outline cards (`pos.x <= 0`) flow into balanced auto-column wrap layout.
    2. Implement live 20pt magnetic grid attraction (`TreeLayout.snapToGrid(point, gridSize: 20.0)`) during drag, bounding coordinates to `max(20.0, ...)`.
    3. On drag end: if overlap >= 25% with another card, reparent as child (`onReparent`); if dropped on empty canvas, commit a single `onMove(card.id, snappedOrigin)` call. If a child card is dragged > 320pt away from its parent tree, detach it (`onReparent(card.id, nil)`).

- **Card Deck Selection, Hierarchy Scope & Topic Promotion**:
  - **Trap**: If `AddToDeckSheet` only shows custom decks, users who have not yet created a custom deck see an empty list and cannot add to any existing deck shown on the Review page.
  - **Rule**:
    1. Provide both the floating toolbar button on selected cards and the docked bottom toolbar button with tooltip `Add to Review Deck`.
    2. In `AddToDeckSheet`, display a scrollable radio list of all available decks (custom decks + active topic review sets) showing title and card count capsule badges, alongside a dedicated "Or Create a New Deck" radio row with text field.
    3. If a card has descendants, allow choosing between "This note only (1 card)" and "This note + all N child notes".
    4. If the user chooses an existing topic deck, seamlessly promote it by creating a `card_decks` record with matching ID, backfilling existing topic cards into `deck_cards`, and inserting the new card(s).

- **`VStack` with `.frame(maxHeight:)` Does NOT Clip or Scroll Children**:
  - **Trap**: Applying `.frame(maxHeight: 160)` to a plain `VStack` does not clip child views or provide scrolling. In SwiftUI, the `VStack` measures full height but reports 160pt to the parent layout, which places subsequent views (such as text fields or instruction labels) directly on top of overflowing child views, causing visual collisions and making items unreachable.
  - **Rule**: Always wrap overflowable lists in an explicit `ScrollView(.vertical, showsIndicators: true)` with an explicit `.frame(height: calculatedHeight).clipped()`. Ensure the outer dialog has adequate height (`.frame(width: 480, height: sheetHeight)`) without nested outer scroll containers so trackpad and mouse-wheel events route cleanly to the list.

- **`AddToDeckSheet` New Deck Focus & Mode Synchronization**:
  - **Trap**: Using `.onTapGesture` on or around a SwiftUI `TextField` does not fire when the user clicks into the text field because AppKit's `NSTextField` intercepts and swallows the mouse-down event. If the view relies on `onTapGesture` to switch `deckChoiceMode` from existing deck (0) to new deck (1), `deckChoiceMode` remains 0, and clicking "Add to Deck" silently ignores the user's typed deck name, adding the card to the first existing deck instead.
  - **Rule**: Use `@FocusState private var isNewDeckFieldFocused: Bool` bound to `TextField.focused($isNewDeckFieldFocused)`. Add `.onChange(of: isNewDeckFieldFocused) { if $0 { deckChoiceMode = 1 } }` and `.onChange(of: newDeckTitle) { if !$0.isEmpty { deckChoiceMode = 1 } }`. In `submit()`, prioritize `newDeckTitle` whenever it is non-empty (`!trimmed.isEmpty`), ensuring user-typed deck names are never lost or bypassed. When an existing deck is clicked, explicitly clear `newDeckTitle = ""` and set `isNewDeckFieldFocused = false`.

- **Column Container Grid Model vs Free Anchored Roots in MindMap Canvas**:
  - **Trap**: Splitting root cards into `anchoredRoots` vs `autoRoots` in `TreeLayout` causes moved cards to collide and overlap with existing cards. When a card is moved and assigned `mindPos`, it is removed from `autoRoots` and rendered at its raw `mindPos`. Meanwhile, `autoRoots` reshuffles the remaining cards and places one of them at the exact same location as the moved card. Furthermore, raw MarginNote coordinates (`mind_y = 50,000+`) create massive vertical gaps if treated as absolute canvas coordinates.
  - **Rule**:
    1. Define existing card columns as **Column Containers**. Root cards are partitioned into column containers based on horizontal proximity clustering (`colBaseX`).
    2. Within each column container, cards are stacked strictly sequentially: `nextY = max(colStartY, previousCardSubtreeBottom + verticalSpacing)`. No two cards in the same column can ever collide or overlap.
    3. Columns are spaced horizontally such that `nextColumn.baseX = max(colBaseX, previousColumnMaxX + horizontalSpacing)`. No two columns or their branches can ever collide.
    4. During drag: the card smoothly follows the mouse (`dragLocations[card.id] = mouseLocation`).
    5. On drag end: determine target column container based on `dropCenterX` (or create a new column if dragged beyond the rightmost column), determine insertion slot based on `dropCenterY`, and compute updated non-overlapping positions for all cards in the column in a single SQLite batch transaction (`updateCardPositions`).

- **Mouse-Position-Based "Become Child" vs Bounding Box Overlap in MindMap Dragging**:
  - **Trap**: Using dragged card bounding box intersection (`draggedRect.intersection(otherFrame)`) to detect when a note card should become a child causes unintended reparenting. When a user drags a large or multi-line card past other cards to reorder or move it, the card's rectangular edges intersect adjacent cards even when the user's cursor is in the gutter between columns. The card inadvertently turns into a child note instead of moving into the column container grid.
  - **Rule**:
    1. Base "Become child" detection strictly on **mouse cursor position**, NOT the dragged card's bounding box:
       ```swift
       let mouseCanvasPoint = viewport.screenToCanvas(value.location)
       let overlapTarget = findMouseOverlapTarget(draggedID: card.id, mousePoint: mouseCanvasPoint, frames: staticFrames)
       ```
    2. In `findMouseOverlapTarget`:
       - Recursively exclude all descendants of `draggedID` to prevent cycle generation.
       - Check `layoutResult.visibleCardIDs.contains(other.id)` to ignore folded or culled cards.
       - Test `otherFrame.contains(mousePoint)`. Only if the mouse cursor is strictly inside another card's area does "Become child" trigger.
    3. If the mouse is outside other cards (even if the dragged card's physical shape overlaps other cards), treat the drop as a column container grid movement. The dragged card will snap into the nearest column and push other cards away, guaranteeing zero collisions without accidental reparenting.

- **`NSUndoManager` Notification Trap & Reactive Undo Button State in SwiftUI**:
  - **Trap 1**: `NSUndoManager` does NOT post `.NSUndoManagerDidUndoChange` when an undo action is registered. It only posts `didUndoChangeNotification` when an undo is *executed* (i.e. `undo()` is called). Observing only `didUndoChange` and `didRedoChange` means `AppModel.objectWillChange.send()` is never called when actions are registered, leaving `canUndo` as `false` in SwiftUI views and keeping the Undo toolbar button disabled.
  - **Trap 2**: High-level mutating actions (e.g. `moveCardsBatch`, `reparentCard`, `createChildCard`, `createSiblingCard`, `createFreeNote`, `indent`, `outdent`, `reorder`) that bypass single-card `updateCard` leave the undo manager empty unless explicitly wired.
- **TreeLayout Subtree Traversal & Avoid $O(N^2)$ `allDescendants` Linear Scans in Column Layout**:
  - **Trap**: In `TreeLayout.layout`, determining the rightmost edge of a column container by executing `sortedColumn.flatMap { [$0.id] + $0.allDescendants(in: cards).map(\.id) }` caused an immediate app hang upon opening topics with hundreds of cards (e.g. Ahrens with 685 cards). In `allDescendants`, running `cards.filter { $0.groupNoteId == parentId }` at every BFS node performs a full linear scan over all `NoteCard` structs, causing millions of struct copies and retains on the main thread and pegging CPU at 100%.
  - **Rule**:
    1. In `TreeLayout.layout`, track `currentColumnMaxX = max(currentColumnMaxX, frame.maxX)` directly inside `place(_:depth:baseX:)` as each card and child is positioned. This computes the exact rightmost edge of the column and all its branches in **$O(1)$** per card with zero allocations. Never call `allDescendants` to compute column bounds.
    2. In `NoteCard.allDescendants(of:in:)`, pre-group `let childrenByParent = Dictionary(grouping: cards.filter { $0.groupNoteId != nil }, by: { $0.groupNoteId! })` once upfront. BFS steps then perform $O(1)$ dictionary lookups rather than filtering the entire array, reducing complexity from $O(N^2)$ to $O(N)$.
    3. Keep `NSUndoManager` observers focused on committed state changes (`.NSUndoManagerDidCloseUndoGroup`, `.NSUndoManagerDidUndoChange`, `.NSUndoManagerDidRedoChange`), avoiding `.NSUndoManagerDidOpenUndoGroup` to eliminate spurious invalidation cycles during view evaluation.

- **PDF Navigation, Flashcard Review Jumps & Coordinate Synchronization**:
  - **Trap 1: Continuous Display Mode Lazy Rendering**: In PDFKit with `.singlePageContinuous` or `.continuous` display mode, pages outside the current viewport are not laid out. Calling `pdfView.convert(point, from: page)` for a page without calling `pdfView.go(to: page)` returns `(0, 0)`. The scroll position then clamps to `(0, 0)`, sending the document to the very beginning (page 0). Always call `go(to: page)` first before computing bounds and scrolling to center.
  - **Trap 2: Asynchronous View Layout Post-Sheet Dismissal**: When jumping to PDF from a sheet modal (like `FlashcardReviewView`), `InteractivePDFView` or `StudyWorkspaceView` may be newly mounted or in mid-transition where `clipView.bounds.height <= 10` or `documentView.bounds.height <= 10`. Any scroll calculation performed immediately will evaluate to zero. Detect unlaid out dimensions and re-attempt `scrollToCenter` via `DispatchQueue.main.asyncAfter(deadline: .now() + 0.05)`.
  - **Trap 3: SwiftUI Binding Desynchronization & Reversion to Page 0**: In `PDFReaderView`, if `isNewJump` sets `context.coordinator.lastPageIndex = jumpTarget.pageIndex` but the parent `@Binding var currentPageIndex` remains at 0, subsequent view evaluations (e.g. triggered by selection or toolbar changes) trigger `else if lastPageIndex != currentPageIndex`, immediately navigating `view.go(to: page(at: 0))`. Always synchronize `currentPageIndex = jumpTarget.pageIndex` during `isNewJump`.
  - **Trap 4: Stale `internalJumpTarget` Masking External `jumpTarget`**: In container views, tracking internal navigation with `internalJumpTarget ?? jumpTarget` causes stale internal targets (from TOC or history buttons) to permanently shadow external jump commands. Always prioritize external `jumpTarget ?? internalJumpTarget` and clear `internalJumpTarget = nil` when external `jumpTarget` changes.
  - **Trap 5: Cross-Topic Flashcard Review Jumps & MindMap Focus**: Cards in custom or cross-topic review decks may belong to topics other than `selectedTopicID`. When jumping to PDF:
    1. Switch to the card's topic (`selectTopic(topic)`), ensuring `mindMapCards` and `studyDocuments` load the card.
    2. Switch to the card's document (`switchToDocument(doc)`).
    3. Unfold any folded ancestor cards (`unfoldAncestors(of: card.id)`) so the card is visible in `TreeLayout`.
    4. Set `selectedCardID = card.id`, `activeToolbarOwner = .pdf`, and pass `cardIDToCenter: $model.cardIDToCenter` to `MindMapCanvasView`.
    5. In `MindMapCanvasView`, handle `cardIDToCenter` in `onAppear`, `onChange(of: cardIDToCenter)`, and `onChange(of: proxy.size)` to guarantee centering even across view mounts.
    6. Include a fallback in `activePDFCards` to load `selectedCardID` directly from the database if not yet cached in `mindMapCards` or `documentCards`.

- **Document and MindMap Position Persistence Across Sessions & App Restarts**:
  - **Trap 1: Disk I/O Thrashing & UI Freezes on Active Scrolling / Dragging**:
    High-frequency gesture events (trackpad momentum scrolling in PDFKit, canvas dragging / pinch-to-zoom in SwiftUI) fire up to 120 times per second. Executing synchronous SQLite `UPDATE` statements on every event immediately causes main-thread frame drops, disk thrashing, and beachball hangs.
    - **Rule**: Update in-memory state dictionaries (`documentCurrentPage`, `documentPageOffsets`, `documentMindPan`, `documentMindZoom`, `topicMindPan`, `topicMindZoom`) synchronously for instant 0-latency UI access, and debounce SQLite writes using a 300ms timer (`schedulePositionSave()`).
    - **Rule**: Synchronously commit all pending updates (`flushPendingPositions()`) upon document switching (`switchToDocument`), workspace exit, sidebar tab changes, and application shutdown (`NSApplication.willTerminateNotification`).
  - **Trap 2: Overwriting Saved Reading Positions with Transient Defaults**:
    Upon loading a PDF, `PDFView` initializes at page 0 before layout completes or before programmatic restoration executes. If scroll or page-change observers broadcast immediately during view setup, they will overwrite the user's saved position (e.g. page 15) with page 0.
    - **Rule**: Set an internal guard flag (`isRestoringPosition = true`) during `restorePosition` and release it only after layout settles (`DispatchQueue.main.asyncAfter(deadline: .now() + 0.20)`). Suppress `onPositionChanged` callbacks while `isRestoringPosition` is active.
    - **Rule**: In `insertDocument`, if an existing database document already has non-zero position data (`lastPageIndex > 0 || lastPageOffsetY > 0 || mindPanX != nil`), never overwrite it with default zeros/nils from re-import or discovery scans.
  - **Trap 3: Zoom-Independent PDF Page Offset Calculation**:
    Storing raw viewport scroll offsets (`clipView.bounds.origin.y`) fails because window resizes and display scale factors alter absolute scroll coordinates.
    - **Rule**: Calculate position relative to page coordinate space:
      ```swift
      let topPointInView = NSPoint(x: bounds.midX, y: isFlipped ? bounds.minY + 5 : bounds.maxY - 5)
      let pointInPage = convert(topPointInView, to: page)
      let pageBounds = page.bounds(for: .cropBox)
      let offsetY = max(0, pageBounds.maxY - pointInPage.y)
      ```
      To restore: `PDFDestination(page: page, at: CGPoint(x: pageBounds.minX, y: max(pageBounds.minY, pageBounds.maxY - offsetY)))` and call `view.go(to: dest)`. Because PDF page points are always 72 points/inch in PDF space, this is completely zoom- and window-size independent.
  - **Trap 4: Viewport Restoration Priority in MindMap Canvas**:
    Calling `zoomToFit` on view appear resets the user's canvas position to fit all nodes from the beginning every time a document or notebook is opened.
    - **Rule**: In `MindMapCanvasView.onAppear` and `.onChange(of: selectedTopic?.id)`, respect strict priority:
      1. `cardIDToCenter` (explicit request to focus a card, e.g. review jump)
      2. `initialPanOffset` & `initialZoomScale` (saved session position)
      3. `selectedCardID` (if no saved position exists)
      4. `zoomToFit(nodes:)` (fallback for new notebooks without saved positions)
    - **Rule**: Only emit `onViewportChanged` when `hasInitialFitted == true` to prevent initial default viewport coordinates `(40, 40)` from broadcasting.

- **Startup Default View & Recency Timestamp Preservation**:
  - **Trap: Artificial Timestamp Clobbering on App Launch**:
    Calling document loading logic (`reloadStudySet()`, `switchToDocument()`) during `AppModel.init()` automatically writes `Date()` to SQLite via `updateDocumentLastVisited(...)` and `updateTopicUpdatedAt(...)`. This artificially bumps the first document or hardcoded test topic to the top of the "Recent" sort order on every app restart, completely distorting user recency history.
    - **Rule**: The app must initialize to the Document shelf view by default (`selectedMainTab = .document`, `isInStudyWorkspace = false`).
    - **Rule**: Never call `switchToDocument` or force-open study workspaces in `AppModel.init()`. Wait for explicit user action (e.g. clicking a document in the shelf or selecting a topic in Study notebooks) before loading documents and touching recency timestamps.

- **PDF Annotation Cursor Scaling & Page Edge Clamping**:
  - **Trap: Cursor Bloat & Page Edge Clipping on Small / Zoomed PDFs**:
    PDF page annotations (`PDFAnnotation`) live in PDF page point space. Using fixed point values (e.g. `lineHeight + 14`, `knobSize = 11pt`) causes cursors to scale by `scaleFactor`. In small-page PDFs (such as paperbacks with 327pt page width) where `scaleFactor` is 2.5x to 3x, the cursor becomes massive (60px tall, 28px wide knob). Furthermore, when text is near page margins, unconstrained annotations extend past `page.bounds(for: .cropBox)` and get partially clipped/blocked by the edge of the PDF.
    - **Rule**: Calculate cursor handle dimensions inversely proportional to zoom:
      `let currentScale = max(0.2, self.scaleFactor)`
      `let stemWidth = max(1.0, 2.0 / currentScale)`
      `let stemHeight = lineHeight + (4.0 / currentScale)`
      `let knobSize = max(5.0, 10.0 / currentScale)`
      This ensures handles remain crisp and consistent on screen (~2px stem, ~10px knob) across all document formats and zoom levels.
    - **Rule**: Strictly clamp both stem and knob centers within `page.bounds(for: .cropBox)` with padding:
      `clampedKnobX = max(cropBox.minX + knobSize/2 + pad, min(point.x, cropBox.maxX - knobSize/2 - pad))`
      `clampedKnobY = max(cropBox.minY + knobSize/2 + pad, min(knobY, cropBox.maxY - knobSize/2 - pad))`
      This prevents handles from ever bleeding outside the page cropBox or being clipped by the edge of the PDF.

- **Floating Popover Toolbar Sizing & View Boundary Clamping**:
  - **Trap: Hardcoded Toolbar Dimensions & Unclamped Overflows**:
    Hardcoding popover toolbar width (e.g. 520pt) when actual SwiftUI content requires 610pt causes right-side buttons (e.g. font format, trash) to be clipped inside the hosting view. Positioning without strict boundary clamping allows the toolbar to bleed past the right window edge (blocking scrollbars) or above the top window edge when selections start near the top of the viewport.
    - **Rule**: Always dynamically measure the toolbar's intrinsic size via `NSHostingView(rootView: measureView).fittingSize`.
    - **Rule**: Apply strict 4-edge clamping:
      `let minX: CGFloat = 10.0`
      `let maxX: CGFloat = max(minX, bounds.width - toolbarWidth - 18.0)`
      `x = max(minX, min(x, maxX))`
      `let minY: CGFloat = 8.0`
      `let maxY: CGFloat = max(minY, bounds.height - toolbarHeight - 8.0)`
      `y = max(minY, min(y, maxY))`
      This guarantees the popover toolbar is 100% visible inside the window at all times, with its arrow properly pointing towards the selection knob without distortion.

- **PDFKit Annotation Custom Drawing vs Native Subtypes with Non-Zero CropBox Origins**:
  - **Trap: Custom `draw(with:in:)` Displacements and Crescent Clipping on Non-Zero CropBox PDFs**:
    Overriding `draw(with:in:)` in `PDFAnnotation` subclasses and drawing `context.fillEllipse(in: bounds)` assumes the drawing context aligns directly with annotation bounds. On PDFs with non-zero `cropBox.origin` (such as Screenplay's `cropBox.origin.x = ±4.0`), PDFKit's tile rasterizer passes a clipping rect and CTM shifted by `cropBox.origin`. This causes custom-drawn shapes to be drawn outside their tile clipping rect (appearing as clipped crescents or slivers) and displaced horizontally from native `.square` annotations, making the selection knob appear disconnected from the vertical pole.
    - **Rule**: Prefer PDFKit's native `PDFAnnotationSubtype.circle` with `interiorColor = color` and `border.lineWidth = 0` over overriding `draw(with:in:)`. Native PDFKit drawing handles non-zero cropBox origins, rotation, and sub-pixel alignment seamlessly without custom drawing bugs.
    - **Rule**: Always share the exact same `clampedX` horizontal center for both stem and knob (`clampedX = max(cropBox.minX + halfKnob + pad, min(point.x, cropBox.maxX - halfKnob - pad))`), and overlap in Y (`knobBounds.minY = barBounds.maxY - overlap` for start handle, `knobBounds.maxY = barBounds.minY + overlap` for end handle). Both stem and knob must be clamped within `cropBox.minY + pad ... cropBox.maxY - pad` so neither can be cut off by PDF page edges.

- **Decoupling Real-Time Viewport / Scroll Tracking from Root `@Published` State**:
  - **Trap: Full-Application View Redraw Thrashing During Continuous Scroll / Pan**:
    Storing continuous navigation coordinates (like `documentCurrentPage`, `documentPageOffsets`, `documentMindPan`, `documentMindZoom`) as `@Published` properties on the root `AppModel` causes every scroll notification in `PDFReaderView` and every frame of panning in `MindMapCanvasView` to fire `AppModel.objectWillChange.send()`. This forces the entire application window (all split panes, toolbars, and canvases) to re-evaluate body and layout at 60/120Hz during active scrolling and panning, causing dramatic lag and sluggishness. Spawning unthrottled Swift concurrency `Task`s on every mouse move compounds the issue.
    - **Rule**: In-memory position caches used solely for restoration on document switch or persistence to disk MUST NOT be `@Published`. Store them as plain properties on the model.
    - **Rule**: Throttle high-frequency scroll notifications (e.g. at most once every 250ms during active scrolling + 300ms debounce on rest) and canvas viewport updates (e.g. 200ms debounce). Use lightweight `DispatchWorkItem` on the main queue for debounced saves instead of allocating concurrency `Task`s.
    - **Rule**: Never instantiate ad-hoc `NSHostingView(rootView: ...).fittingSize` during continuous `mouseDragged` events. Cache measured toolbar sizes per mode, hide action toolbars during active dragging, and show them cleanly on `mouseUp`.

- **MindMap Card Selection Outline, Multi-Line Layout & Inset Borders**:
  - **Trap 1: Header / Content Width Mismatch Inside `VStack`**:
    In `CardNodeView`, placing `.frame(maxWidth: .infinity)` *before* `.fixedSize(horizontal: false, vertical: true)` on multi-line title text inside an `HStack` within an unconstrained `VStack` causes SwiftUI's layout solver to size the header view based on ideal wrapped line lengths rather than expanding to the parent card frame (e.g. 220pt or 240pt). When `MindMapCanvasView` centers or pads the card view, a 2-5 pixel strip of `cardBodyBackground` (cream/white) is exposed along the edge of the colored accent header. Inside the blue dashed selection border, this appears as an un-aesthetic "white stroke" or "white edge".
  - **Trap 2: Double-Border Bleed Through Selection Dashes**:
    Drawing `RoundedRectangle.stroke(cardColors.border, lineWidth: 1)` unconditionally under `selectionOverlay` (`RoundedRectangle.strokeBorder(MarginNoteTheme.cursorBlue, style: StrokeStyle(lineWidth: 1.5, dash: [4, 3]))`) causes the light/pastel card border to stick out 0.5pt outside the card perimeter (since `.stroke` centers on the border while `.strokeBorder` insets inside) and shine through the dash gaps `[4, 3]` as a light/white outline around the selection.
  - **Rule**:
    1. In `CardNodeView`, apply `.fixedSize(horizontal: false, vertical: true)` *before* `.frame(maxWidth: .infinity, alignment: .topLeading)` on multi-line text, and apply `.frame(maxWidth: .infinity, alignment: .topLeading)` to the outer `VStack` so all card sections (accent header, excerpt body, and docked action bar) always expand to 100% of the parent card frame without any background bleed.
    2. When `isSelected == true`, hide the underlying card border: `.stroke(isSelected ? Color.clear : cardColors.border, lineWidth: 1)`. When selected, the card perimeter is cleanly defined exclusively by `selectionOverlay`, eliminating any underlying border bleed through dash gaps or outer perimeter halos.

## MarginNote Database Forensics, Media Storage & Space Optimization
- **CoreData External Storage Duplication & Video Slicing Trap**:
  - **Diagnostic Discovery**: In MarginNote's 83 GB backup, 94.7% of the total size (73.5 GB) is video. MarginNote stores full source lecture videos (45.4 GB) and, when a user excerpts a video note, physically trims and re-encodes a standalone MP4 video clip (averaging 20–50 MB each, totaling 28.18 GB across 1,552 files) inside `MarginNotes.sqlite.files`.
  - **Rule**: Never duplicate video media into database storage. Video note cards must store non-destructive time ranges: `{ bookMD5, start_time: Double, end_time: Double }`. Playback is handled dynamically via `AVPlayer.seek(to:)` with boundary observers. Store only a single lightweight HEIC/JPEG poster frame thumbnail (~30–50 KB) per video card, completely eliminating tens of gigabytes of duplicate media.
- **SQLite Binary Blob Inlining vs Content-Addressable Storage (CAS)**:
  - **Diagnostic Discovery**: MarginNote stores 12,470 uncompressed 32-bit RGBA PNG crops directly inside `ZMEDIA.ZDATA` in the SQLite database, bloating the `.sqlite` file from ~20 MB to 1,190 MB (91.6% blob payload). This invalidates SQLite B-Tree page caches, slows database lock acquisition, and consumes hundreds of megabytes of RAM during queries.
  - **Rule**: Keep SQLite databases strictly relational and blob-free. Store image attachments in a dedicated Content-Addressable Storage directory (`MediaStorage`, keyed by SHA-256 hash). SQLite tables (`cards`) should only store the hash string. This maintains SQLite file size under 20 MB for tens of thousands of cards and yields sub-millisecond query latencies.
- **Image Compression & Hardware Acceleration (HEIC/WebP)**:
  - **Diagnostic Discovery**: Converting raw PNG excerpt crops to HEIC (quality 80–85) achieves 76% to 87% space savings using Apple Silicon's hardware image encoder.
  - **Rule**: Compress all visual excerpt crops to HEIC or WebP. Furthermore, for vector PDF documents that already exist on disk, render text highlight excerpts on the fly directly from the PDF (`PDFPage.draw(with: .cropBox, to:)`) instead of persisting static image crops to disk.
- **SQLite Connections Over Network Shares (SMB / NFS)**:
  - **Trap**: Opening SQLite databases directly on network shares (e.g. `/Volumes/omv/...`) with standard file paths triggers `database is locked` or I/O errors due to SMB lock incompatibilities with SQLite WAL mode.
  - **Rule**: Always open remote or backup SQLite databases in read-only immutable mode using URI filenames: `sqlite3_open_v2("file:/path/to/db.sqlite?immutable=1", &db, SQLITE_OPEN_READONLY | SQLITE_OPEN_URI, nil)` (or Python `sqlite3.connect("file:...?immutable=1", uri=True)`).
- **CoreData `ZHIGHLIGHT_PIC` Multi-Segment Selection & Crop Extraction**:
  - **Diagnostic Discovery**: MarginNote visual excerpt cards store their bounding geometry and crop image references inside `ZBOOKNOTE.ZHIGHLIGHT_PIC` as an `NSKeyedArchiver` serialized dictionary containing `paint` (MD5 of crop image in `ZMEDIA.ZDATA`) and `selLst` (array of `{pageNo, rect, imgRect, rotation}`).
  - **Rule**: Deserialize `ZHIGHLIGHT_PIC` using `NSKeyedUnarchiver(forReadingFrom:)` with `requiresSecureCoding = false` (or `PropertyListSerialization`). Extract all selection bounding boxes across pages into multi-segment `HighlightRect` arrays. If `paint` is present, fetch the raw crop data on demand from `ZMEDIA` (avoiding bulk in-memory table loads) and re-encode to hardware-accelerated HEIC in `MediaStorage`, saving 85% disk space.
- **Normalized Video Excerpt Timestamps (`MN3VIDEO`)**:
  - **Diagnostic Discovery**: In MarginNote, video note coordinates are stored in `ZSTARTPOS` and `ZENDPOS` as `MN3VIDEO|<duration>|<fraction>`, where timestamp in seconds equals `duration * fraction`.
  - **Rule**: Parse `ZSTARTPOS` and `ZENDPOS` using the formula `seconds = duration * fraction`. Persist `video_start_time` and `video_end_time` directly as standard `Double` seconds on the card, and generate an on-demand HEIC poster frame via `AVAssetImageGenerator` at `video_start_time` when no thumbnail exists.
- **SQLite FTS5 Full-Text Search Virtual Tables with Content Sync Triggers**:
  - **Rule**: For sub-millisecond full-text search across tens of thousands of cards without duplicating text storage in SQLite, create an external-content FTS5 table:
    ```sql
    CREATE VIRTUAL TABLE IF NOT EXISTS cards_fts USING fts5(
        title, highlight_text, notes_text, tags,
        content='cards', content_rowid='rowid',
        tokenize='unicode61 remove_diacritics 2'
    );
    ```
    Synchronize automatically using SQLite triggers (`cards_ai`, `cards_ad`, `cards_au`) linked to `cards.rowid`, and call `INSERT INTO cards_fts(cards_fts) VALUES('rebuild');` on migration to index pre-existing records.

## Media & Document Handling (Video, Audio & Large Files)
- **Streaming Hashing for Multi-Gigabyte Media**:
  - **Trap**: Using `Data(contentsOf: url)` or `Insecure.MD5.hash(data:)` on video files (e.g. 5–40 GB course recordings) exhausts system RAM and triggers out-of-memory crashes.
  - **Rule**: Always compute file hashes using chunked streaming via `FileHandle` (e.g. 1 MB buffers with `Insecure.MD5`). Cache the computed MD5 in a sidecar `.md5` file next to the media file (`<file>.md5`). When indexing or checking existence, read the sidecar first to achieve sub-millisecond document discovery without I/O thrashing.
- **SwiftUI + AVPlayer Concurrency & State Isolation**:
  - **Trap**: Directly attaching `addPeriodicTimeObserver(..., queue: .main)` inside a SwiftUI `View` struct triggers Swift 6 compiler errors (`main actor-isolated property can not be mutated from a Sendable closure`). Modifying `@State` variables from escaping closures creates race conditions and view tearing.
  - **Rule**: Encapsulate `AVPlayer`, time observation, and playback status into a dedicated `@MainActor final class MediaPlaybackCoordinator: ObservableObject`. The view references the coordinator via `@StateObject`. Use `Task { @MainActor in ... }` or `DispatchQueue.main.async` in the time observer block to update `@Published` variables safely on `@MainActor`.
- **Drag-and-Drop URL Collection with Concurrency Safety**:
  - **Trap**: Mutating a captured `var collectedURLs: [URL]` inside `NSItemProvider.loadObject(ofClass: URL.self)` completion blocks fails Swift 6 strict concurrency checks (`mutation of captured var in concurrently-executing code`).
  - **Rule**: Collect URLs using a thread-safe helper class (`final class URLCollector: @unchecked Sendable` with an `NSLock`) and dispatch the final notification to the main thread via `DispatchGroup.notify(queue: .main)`.
- **Multi-Format Document Pipeline**:
  - **Rule**: Broaden document pickers and drop handlers to accept common video (`mp4`, `mov`, `m4v`, `mkv`, `avi`, `webm`), audio (`mp3`, `m4a`, `wav`, `aac`, `flac`, `aiff`, `caf`), and documents (`pdf`, `epub`). For video and audio documents, `Document.totalPages` stores duration in rounded seconds. In `StudyWorkspaceView`, dynamically branch between `MarginNotePDFContainerView` (for PDFs) and `MediaPlaybackContainerView` (for Video and Audio).
- **AVKit Linkage & Demangling Crash on macOS (`So12AVPlayerViewC`)**:
  - **Trap**: Using SwiftUI's `VideoPlayer(player:)` or AppKit's `AVPlayerView` in a Swift Package Manager executable target without explicitly linking `AVKit.framework` crashes immediately at runtime with `failed to demangle superclass of VideoPlayerView from mangled name 'So12AVPlayerViewC': unknown error`. SPM does not automatically pass `-framework AVKit` unless declared in `linkerSettings`.
  - **Rule**: Always declare `.linkedFramework("AVKit")` in `linkerSettings` for both library and executable targets in `Package.swift`. Additionally, prefer an `NSViewRepresentable` wrapping `AVPlayerView` with `controlsStyle = .none` so that video playback is clean, directly linked, and does not display conflicting built-in overlay controls over custom scrubbers and study toolbars.
- **AppKit `AVPlayerView` Subview Hit-Testing Swallowing Clicks**:
  - **Trap**: Subclassing `AVPlayerView` and overriding `mouseDown(with:)` without overriding `hitTest(_:)` fails to receive single clicks. `AVPlayerView` contains internal private layer and view descendants (`AVPlayerLayer`, `AVPlayerViewPrivate`). When a click occurs, `super.hitTest(point)` returns one of these internal subviews, which consumes the click without forwarding to `mouseDown:` up the responder chain. SwiftUI's `.onTapGesture` on parent or sibling views also fails to trigger because the underlying AppKit view hierarchy intercepts the event.
  - **Rule**: In `CustomAVPlayerView`, override `hitTest(_ point: NSPoint) -> NSView?` to intercept subview hits:
    ```swift
    public override func hitTest(_ point: NSPoint) -> NSView? {
        guard super.hitTest(point) != nil else { return nil }
        return self
    }
    ```
    Returning `self` ensures `mouseDown(with:)` is delivered directly to `CustomAVPlayerView`. Attach an `NSClickGestureRecognizer` as secondary backup, and apply a 100ms timestamp debounce guard in `MediaPlaybackCoordinator.togglePlayPause()` to prevent double toggling.
- **Zero-Friction Single-Button Excerpting**:
  - **Rule**: Avoid interrupting the user's flow with modal sheets or naming prompts when creating video excerpts. Merge "Mark In" and "Mark Out" into a single stateful button. First click sets `markInTime = currentTime`. Second click computes `min(inTime, outTime) ... max(inTime, outTime)`, invokes `onCreateVideoCard(start, end, "")` with an empty title, and resets mark state immediately. The user can rename or edit notes directly on the card in the MindMap later.
- **Filmstrip Timeline Track & Keyframe-Decoded Thumbnails**:
  - **Rule**: In video scrubber tracks, generate filmstrip preview frames asynchronously using `AVAssetImageGenerator` with `maximumSize = CGSize(width: 160, height: 90)` and `requestedTimeToleranceBefore / After = CMTime(seconds: 2.0)`. Tolerances enable fast keyframe/I-frame decoding, allowing 16 preview frames to decode in under 50ms on Apple Silicon with negligible RAM footprint (~3 MB). Overlay note ranges with the card's theme colors (`MarginNoteTheme.cardColors(for: card.colorIndex)`), vertical cap handles (`[ ... ]`), and format ruler ticks using `MediaDocumentHelper.formatRulerTime` (e.g. `3m20s`).
- **Eliminating Double-Click Play/Pause Stutter**:
  - **Trap**: Wiring both `mouseDown(with:)` and an `NSClickGestureRecognizer` (or a parent SwiftUI `.onTapGesture`) to toggle playback causes a single human mouse click (down + up across 100–180ms) to trigger twice if the debounce threshold is shorter than the click duration, causing the video to start and instantly stop.
  - **Rule**: For AppKit view wrappers like `CustomAVPlayerView`, rely exclusively on `NSClickGestureRecognizer` (which fires only once on mouse release) and omit `mouseDown(with:)` callback triggers. Remove duplicate SwiftUI `.onTapGesture` on video containers, and enforce a 300ms debounce guard in `MediaPlaybackCoordinator.togglePlayPause()`.
- **SwiftUI `ZStack` Default Vertical Centering Trap for Borders**:
  - **Trap**: Inside a `ZStack` with `.leading` alignment (where vertical alignment defaults to `.center`), placing `Rectangle().frame(height: 1.5).offset(y: 0)` causes the rectangle to be drawn centered at `height / 2`, slicing a horizontal dividing line right across the vertical center of the track.
  - **Rule**: Always anchor container layouts to `ZStack(alignment: .topLeading)` or use `RoundedRectangle(cornerRadius: ...).strokeBorder(...)` so border strokes map strictly to view perimeters rather than view centers.
- **Card Excerpt Auto-Stop Boundary Playback**:
  - **Rule**: When an excerpt note card is clicked (in the MindMap or on the timeline track), playback should seek to `videoStartTime` and play until `videoEndTime`, automatically pausing at the boundary. Use a high-frequency (50ms) periodic time observer to clamp and pause at `stopAtTime`, and clear the boundary whenever the user manually scrubs or toggles playback.
- **Preventing SwiftUI Text Truncation / Ellipsis in Toolbar Controls**:
  - **Rule**: Rigid fixed button widths (e.g. `frame(width: 32)`) cause numerical strings like `"0.75"` and `"1.25"` to truncate with ellipsis (`"0.75..."`). Always combine horizontal padding (`.padding(.horizontal, 6)`) with `.fixedSize(horizontal: true, vertical: false)` on `Text` views so buttons dynamically fit their exact full text labels without truncation.
- **AVPlayer Rate Mutation & Auto-Play on Document Open**:
  - **Trap**: In AVFoundation, setting `AVPlayer.rate = playbackRate` (where `playbackRate = 1.0`) during setup immediately starts playback. When opening a video document, this causes the video to play unprompted.
  - **Rule**: During player setup/instantiation, always initialize with `newPlayer.rate = 0.0` and `coordinator.isPlaying = false`. Playback must only begin on explicit user action (clicking Play, tapping the video canvas, or selecting a note card).
- **Timeline Playhead Dragging & Note Range Scrubbing**:
  - **Trap**: Checking for containing note cards inside timeline scrubber `DragGesture.onEnded` and calling excerpt playback causes dragging the playhead into a marked note range to unexpectedly start playing.
  - **Rule**: Dragging the playhead must strictly seek to `seekTime` and pause/stop at that exact location. Excerpt range playback should trigger strictly on explicit taps on the note card view or timeline note segment, never on playhead scrub release.
- **Poster Frame Aspect Ratio Preservation & Thumbnail Caching**:
  - **Trap**: Constructing `NSImage(cgImage: cgImg, size: CGSize(width: 148, height: 180))` for a 16:9 video frame forces the `NSImage`'s reported size to a portrait 148:180 ratio. SwiftUI's `.scaledToFit()` then fits this distorted ratio into the card container, squishing horizontal video into a tall portrait rectangle. Furthermore, decoding video frames inside SwiftUI render passes causes scrolling lag.
  - **Rule**: Always construct `NSImage` using the source image's natural pixel dimensions (`NSSize(width: cgImg.width, height: cgImg.height)`). Display inside `DocumentCardView` using `.resizable().aspectRatio(contentMode: .fit)` within a dark letterboxed container (`Color(red: 0.13, green: 0.14, blue: 0.17)`). Cache thumbnails using `@MainActor private let coverThumbnailCache = NSCache<NSString, NSImage>()`.
- **Document Folder Relational Persistence Safety**:
  - **Rule**: When implementing folder hierarchies with `document_folders` and nullable `folder_id` on `documents`, folder deletion must never cascade-delete documents. Always execute `UPDATE documents SET folder_id = NULL WHERE folder_id = ?` prior to deleting the folder row, safely moving all contained documents back to root.
- **Batched Note Card Count Retrieval & Zero-Count Badge Suppression**:
  - **Trap**: Querying card counts for each document in a loop ($N$ queries) causes sluggish shelf reloads on large libraries. Additionally, showing a "0" badge clutters the document grid.
  - **Rule**: Retrieve card counts for all documents in a single batched query: `SELECT book_md5, count(*) FROM cards WHERE book_md5 != '' AND is_deleted = 0 GROUP BY book_md5`. In the UI (`DocumentCardView`), guard badge rendering strictly on `if cardCount > 0`, displaying the badge only when notes exist.
- **Unified Document Thumbnail Visual Language**:
  - **Rule**: Standardize video, audio, and PDF document card thumbnails with the same warm paper fill (`Color(red: 0.93, green: 0.91, blue: 0.86)`). When video or audio documents lack a poster frame, display a clean centered media icon with muted secondary styling, avoiding high-contrast black boxes in the document shelf.
- **Browser-Style Multi-Document Study Tabs & Mixed Media Navigation**:
  - **Rule**: In multi-document study topics, host a browser-style `DocumentTabBarView` atop the media pane. By switching `model.activeDocument` without unmounting `StudyWorkspaceView`, the right pane dynamically switches between `MarginNotePDFContainerView` and `MediaPlaybackContainerView` while keeping the MindMap canvas and active topic intact. When navigating to a card from another document, auto-attach missing documents to the topic, switch the tab, and dispatch seeking/page navigation seamlessly.
- **AppKit/SwiftUI `Menu` Horizontal Expansion in Toolbars**:
  - **Trap**: Using `Menu { ... } label: { ... }` with `.menuStyle(.borderlessButton)` inside an `HStack` without layout constraints causes the underlying AppKit button to expand horizontally to fill all available proposed space, creating massive, stretched buttons.
  - **Rule**: Always apply `.fixedSize()` to `Menu` views in toolbars, headers, and popovers so the button strictly hugs its content dimensions.
- **Nested Button Tap Bubbling in Document & Folder Cards**:
  - **Trap**: Nesting a secondary button (such as a `"..."` more actions button) inside a parent `Button` that wraps the entire card causes clicks on the secondary button to bubble up and trigger the card's open or selection action.
  - **Rule**: Decouple the card into two sibling components within the vertical container: a primary `Button` wrapping the cover and title, and an independent sibling `HStack` for bottom metadata and the `"..."` action popover button.
- **AppKit `Menu` Inset & Misalignment Trap in Vertical Popovers**:
  - **Trap**: Mixing `Menu { ... } label: { ... }` with plain `Button`s inside a vertical popover card (e.g. `DocumentActionCardView`) causes severe alignment discrepancies. On macOS, `Menu` with `.menuStyle(.borderlessButton)` renders as an AppKit `NSPopUpButton` cell. The cell strips child view horizontal padding, injects an unwanted downward chevron arrow next to the label, and shifts the row's icon ~10pt to the left, breaking vertical guide alignment with sibling `.buttonStyle(.plain)` buttons.
  - **Rule**: Never use SwiftUI `Menu` inside custom vertical popovers or menus when aiming for uniform vertical alignment with other buttons. Instead, render a standard `Button` with `.buttonStyle(.plain)` displaying a trailing `chevron.right`, and use local state navigation (`@State private var showingMoveDestinations: Bool = false`) with an interactive back button (`← Move to`). Because every row is a plain `Button` with identical padding (`.padding(.horizontal, 10)`), spacing (`8pt`), and icon framing (`.frame(width: 16)`), icons and text remain strictly aligned along the exact same vertical guide.
- **Nested Folder Relational Integrity & Cycle Prevention**:
  - **Trap**: Allowing arbitrary re-parenting of folders without ancestor traversal can create circular reference cycles (e.g. Folder A moved into Folder B, which is inside Folder A), making the folder tree unreachable or triggering infinite recursion during tree walks.
  - **Rule**: When offering destination targets in "Move to…" (or executing folder reparenting in the database), always validate candidate destinations with an ancestor walk: `candidate.id != folder.id && !isDescendant(candidateChildID: candidate.id, of: folder.id)`. When deleting a folder, safely re-parent all child documents and immediate child folders to the deleted folder's `parentId` (or `NULL` if at root), never cascade-deleting child content.
- **Study Notebook Highlight Isolation vs Global Document Cards**:
  - **Trap**: Merging library-wide document cards (`documentCards = database.cardsForDocument(md5:)`) into active reader cards unconditionally caused all previous highlights across the entire library to appear when studying in a newly created or empty notebook.
  - **Rule**: When inside an active study workspace (`selectedTopicID != nil`), document highlights must be strictly scoped to `mindMapCards.filter { ... card.bookMD5 == activeDoc.md5 }`, ensuring newly chosen notebooks start completely clean and notes from other notebooks remain isolated.
- **Cross-Tab Cursor and Handle Annotation Bleed**:
  - **Trap**: Failing to clear selection state (`selectedCardID`, `jumpTarget`) and annotation handles upon switching document tabs caused PDF page annotations (cursor stems and knobs) from the previous document to render on the newly opened tab.
  - **Rule**: On tab switch (`activeDocument?.id != document.id`), reset `selectedCardID = nil` and `jumpTarget = nil`. In `InteractivePDFView.updateNSView`, when `view.document !== manager.document`, immediately call `clearHandles()`, `clearPendingSelection()`, `selectedSegmentID = nil`, and `hideToolbar()`. In `applyActiveSelection`, guard card matching with `card.bookMD5 == manager.md5` and explicitly call `clearHandles()` in the else branch.
- **Document Tab Bar Positioning Under Top Toolbar**:
  - **Trap**: Placing `DocumentTabBarView` outside the PDF pane in the outer workspace `VStack` positioned tabs above the primary annotation toolbar (`topToolbarHeight`), breaking horizontal alignment with the MindMap header and violating MarginNote 3 layout.
  - **Rule**: Render document tabs as Row 2 directly inside `MarginNotePDFContainerView` and `MediaPlaybackContainerView` beneath Row 1's top toolbar, ensuring top toolbars align horizontally across split panes while tabs sit directly above document canvas.
- **Bottom Floating Toolbar Menu Border Bleed & Hierarchical Move-To Popovers**:
  - **Trap**: Anchoring an AppKit `Menu` on a floating toolbar near the window's bottom edge causes the popup menu to expand downwards and bleed past the bottom window border. Furthermore, displaying destination folders without hierarchical sorting/indentation in individual card popovers prevents users from recognizing nested folder structures.
  - **Rule**: Use a button with `.popover(isPresented: ..., arrowEdge: .top)` on bottom-docked toolbars so menus pop upwards and remain safely inside window bounds. In action card popovers, sort folders hierarchically (`hierarchicallySortedFolders`) and prefix nested items with indentation and `↳ ` matching tree depth.
- **PDF Handle Knob and Stem Sizing in Page Coordinates vs View Scale Factor**:
  - **Trap**: Calculating PDF page annotation dimensions (stem width, stem height, knob radius) as `10.0 / scaleFactor` where `scaleFactor` can be 0.0 or uninitialized before the view's layout completes or during document tab switches. Clamping with `max(0.2, scaleFactor)` causes `10.0 / 0.2 = 50.0` points, resulting in massive, multi-line cursor knobs permanently attached to the PDF page annotations.
  - **Rule**: In `InteractivePDFView.handleDimensions(for:scale:)`, sanitize `scale`: if `scale <= 0.05` or `isNaN` or `isInfinite`, fall back to 1.0. Clamp effective scale to `[0.8, 5.0]` so knobs never exceed 12.0 points and never drop below 4.0 points (`knobSize = max(4.0, min(12.0, 10.0 / effectiveScale))`). This guarantees that cursor knobs never blow up even before view layout finishes.
- **Preserving Selection and Jump Target During Programmatic Card Jumps**:
  - **Trap**: Unconditionally resetting `selectedCardID = nil` and `jumpTarget = nil` inside `switchToDocument(doc)` cancels card focus and jump navigation when a user clicks a note card belonging to a different document tab in multi-document study mode, requiring a second click to focus the card.
  - **Rule**: Parameterize document switching with `switchToDocument(_ document: Document, clearSelection: Bool = true)`. Callers deliberately navigating to a note card pass `clearSelection: false` and explicitly restore `selectedCardID = card.id`, allowing the first click to switch tabs and immediately focus the selected note card.
- **Cascading Relational Deletion of Study Topics**:
  - **Trap**: Deleting from non-existent tables (such as `topic_documents` or `links`) causes SQLite errors that abort topic deletion or cause silent failures inside `try? deleteTopic(id:)`.
  - **Rule**: Ensure `Database.deleteTopic(id:)` queries strictly target valid tables in schema: delete from `deck_cards WHERE card_id IN (SELECT id FROM cards WHERE topic_id = ?)`, `review_items WHERE card_id IN (SELECT id FROM cards WHERE topic_id = ?)`, `card_links WHERE topic_id = ?`, `cards WHERE topic_id = ?`, and finally `topics WHERE id = ?`.
- **Search Bar Auto-Focus Lifecycle via SwiftUI `@FocusState`**:
  - **Trap**: When revealing a search bar or search overlay via button click, users expect to immediately type their search query. Without automatic first-responder focus, the user must click the search icon and then make an unnecessary second click inside the text field to begin typing.
  - **Rule**: Bind `@FocusState private var isSearchFieldFocused: Bool` to the `TextField` with `.focused($isSearchFieldFocused)`. In `.onAppear` (and `.onChange(of: isSearchPresented)` if dynamically toggled), trigger `DispatchQueue.main.asyncAfter(deadline: .now() + 0.05) { isSearchFieldFocused = true }`. Wire `.onExitCommand` to clear text or dismiss search cleanly when pressing Escape.
- **Add Existing Documents vs Import Document in Study Notebooks**:
  - **Trap**: In study workspaces, having the `+` button in the document tab bar and the "+ Add Document…" button in the Manage sheet trigger `NSOpenPanel` (import from disk) causes duplicate imports and prevents users from assembling existing library documents into multi-document study sets.
  - **Rule**: Decouple "Add Existing Document" from "Import Document". The `+` button on the tab bar and the primary "+ Add Document…" button in Manage should present an in-library document selector (`StudyDocumentManagementSheet` with mode `.addExisting`) listing documents in the user's database that are not yet attached to the notebook, equipped with an auto-focused search filter and type badges. Provide a distinct "Import Document…" button (`square.and.arrow.down`) for opening `NSOpenPanel` to import new files from disk.
- **Multi-Document Tab Dynamic Width, Auto-Scrolling, and Dropdown Switcher**:
  - **Trap**: Hardcoding a wide tab width (e.g. `maxWidth: 170`) in a horizontal `ScrollView` hides tabs when 4+ documents are added to a notebook. Standard mouse users cannot scroll horizontally, and off-screen tabs remain invisible and unclickable without an overflow mechanism.
  - **Rule**: Dynamically compute `tabTitleMaxWidth` based on `documents.count` (scaling from 160pt down to 60pt for 8+ documents). Wrap the tabs in `ScrollViewReader` and scroll to `activeDocument.id` with `anchor: .center` on appear and active document change. Provide a compact dropdown menu button (`chevron.down`) next to the tabs listing all study documents with active checkmarks and type icons, ensuring 1-click access to every document regardless of tab count.
- **Selection Cursor Rendering: View-Space Overlay vs PDFAnnotation Rendering (`SelectionCursorOverlayView`)**:
  - **Trap**:
    1. **PDFKit Text Layer Z-Ordering**: In macOS PDFKit, custom `PDFAnnotation.draw(with:in:)` calls are rendered during internal page tile rasterization *underneath* vector text glyphs, OCR layers, and selection highlights. No matter the array order in `page.annotations`, PDF text is always drawn over the annotation, visibly cutting or obscuring the handle stem and knob.
    2. **PDFAnnotation Tile Clipping**: PDFKit clips `draw(with:in:)` to the annotation's bounding box and tile margins. When dragging or scaling, subpixel tile offsets chop circular knobs into semicircles.
    3. **Ghost Cursors**: Rendering cursors in both an overlay and `PDFAnnotation.draw` creates double/ghost cursors with slight subpixel offset artifacts.
  - **Rule**:
    - **Native AppKit Overlay (`SelectionCursorOverlayView`)**: Selection cursor handles must be rendered exclusively in view space by a dedicated `SelectionCursorOverlayView` added to `InteractivePDFView` with `addSubview(overlay, positioned: .above, relativeTo: nil)`.
    - **Event Transparency**: Override `hitTest(_:) -> NSView?` to return `nil` so the overlay never intercepts mouse clicks, selections, or drag gestures.
    - **Coordinate Mapping**: Map page coordinates to view space via `pdfView.convert(point, from: page)`.
    - **Coaxial Stem & Knob**: Group the vertical stem (width: 2.0pt, height: 1.2x line height) and circular knob (radius: 3.2pt) into a single CoreGraphics path sharing the exact same `stemCenterX`. Start knob is pinned to the top tip of the stem; end knob is pinned to the bottom tip of the stem.
    - **No-Op `CursorHandleAnnotation.draw`**: Keep `CursorHandleAnnotation` registered on `page.annotations` purely for unit test metadata assertions, but make its `draw(with:in:)` a complete no-op.
- **MarginNote Sandbox Container Thumbnail Loading (`DocumentShelfView`)**:
  - **Trap**: Hardcoding `!path.contains("Library/Containers/QReader.MarginStudyMac")` in document card thumbnail loaders blocks cover image generation for all documents stored in MarginNote's application sandbox, causing document shelf cards to display empty grey vector placeholders instead of book covers.
  - **Rule**: Remove any path-based container exclusions in thumbnail loaders. As long as `FileManager.default.fileExists(atPath: path)` is true, allow `MediaDocumentHelper` and asynchronous `PDFDocument` loaders to generate cover thumbnails regardless of whether the document resides in `Application Support` or `Library/Containers`.
- **EPUB Document Support & High-Performance Conversion Pipeline (`EPUBConverter`)**:
  - **Trap**: EPUB files are reflowable XHTML packages that lack fixed 2D page geometries. Directly rendering EPUB in dynamic WebViews breaks spatial highlight persistence, mindmap card jump targets, and multi-document study tabs across window resizing.
  - **Rule**: Convert incoming `.epub` files into high-fidelity paginated PDF documents on import using `EPUBConverter`:
    - **Two-Tier Engine**: Convert with PyMuPDF (`pymupdf.open(epub).convert_to_pdf()`) for sub-second (~0.5s) rendering preserving Table of Contents, metadata, and vector text; fall back to Calibre's `ebook-convert` if Python is unavailable.
    - **Caching & Identity**: Cache converted PDFs in `Application Support/MarginGraph/Documents/<md5>.pdf` keyed by the EPUB's unique content hash. Subsequent opens load the cached PDF instantly in 0ms.
    - **Full Feature Parity**: Set `documentType = "epub"` and `filePath` to the converted PDF. This automatically equips EPUB documents with 100% of PDF capabilities: precision text selection, selection cursors, mindmap card excerpting, jump targets, table of contents, bookmarks, search, and multi-document study tabs.
- **PDF Multi-Line Block Excerpt Expansion to Individual Line Rects**:
  - **Trap**: MarginNote 3/4 exports and database imports often store multi-line text excerpts as a single 2D bounding box `CGRect(x, y, width, height)` with `height > 20pt` (often 80-160pt encompassing an entire paragraph). When installing handles or highlights, taking `lineRects.first` and `lineRects.last` on this single bounding box places BOTH cursors at `y = rect.y + rect.height / 2` (floating halfway down the paragraph on an arbitrary line in the middle) rather than at the start of the first line and the end of the last line. Furthermore, passing `height = 160pt` as line height causes cursors and knobs to expand or clamp to their maximum allowed bounds.
  - **Rule**: Always expand block bounding boxes with `PDFHighlightResolver.expandBlockRectsIfNeeded(_ rects:in document:)`. Whenever a rect has `height > 20pt`, query `page.selection(for: box.insetBy(dx: -2, dy: -2)).selectionsByLine()` to extract the exact physical line rects in reading order. If the rect cannot be broken into lines (e.g. image crop), `endpoint(for:start:)` must place the start handle at the top-left of the box (`y = rect.y + rect.height - lineHeight/2`) and the end handle at the bottom-right (`y = rect.y + lineHeight/2`), clamping `lineHeight` to `min(rect.height, 22.0)`.
- **Reading Order Sorting Invariant Across PDF Coordinates**:
  - **Trap**: In PDFKit coordinates, `(0, 0)` is at the bottom-left of the page. Sorting lines by `y` ascending places the bottom-most line first and the top-most line last (inverting reading order). Moreover, combining lines across pages without sorting produces inverted or arbitrary cursor endpoints.
  - **Rule**: Standardize reading order sorting via `PDFHighlightResolver.sortInReadingOrder(_ rects:)`:
    - Sort by `page` ascending first.
    - For the same page, if `abs(r1.y - r2.y) > 4.0`, sort by `r1.y > r2.y` (higher `y` appears earlier on the page from top to bottom).
    - For lines at the same vertical position (`abs(r1.y - r2.y) <= 4.0`), sort by `r1.x < r2.x` (left to right).
    Start handle must attach to `sorted.first` (left edge, top line) and end handle must attach to `sorted.last` (right edge, bottom line).
- **Multi-Document Study Notebook Card MD5 Isolation & Tab Switching**:
  - **Trap**: In multi-document study topics, cards from Doc A and Doc B share the mind map. If `applyActiveSelection` does not verify `card.bookMD5 == manager.md5` with case insensitivity, or if `activePDFCards` uses case-sensitive comparison, selecting a note card for Doc A while viewing Doc B will attempt to resolve page indices and highlight coordinates on Doc B, generating misplaced cursors on unrelated pages.
  - **Rule**: Always normalize MD5 strings to lowercase (`bmd5.lowercased() == activeDoc.md5.lowercased() || bmd5.hasPrefix(...) || activeDoc.hasPrefix(...)`). In `applyActiveSelection`, if `!isActive(card: selected)`, immediately clear handles and hide the toolbar.
- **Asynchronous PDFKit Parsing & Thumbnail Generation in SwiftUI Views**:
  - **Trap**: Initializing `PDFDocument(url:)` or rasterizing page images synchronously inside a SwiftUI view's `body` (e.g. `DocumentCardView`). If any file on disk is locked, requires FileCoordination, or is located on an external/cloud volume, the AppKit main thread blocks in kernel `__open`, freezing the entire application and preventing the main window from ever appearing.
  - **Rule**: Never invoke synchronous `PDFDocument(url:)` inside SwiftUI view bodies. Use an asynchronous image loader off the main thread (`DispatchQueue.global(qos: .utility)`), cache extracted thumbnails in memory (`NSCache` or thread-safe dictionary), and immediately render an instantaneous vector placeholder in `body` while thumbnails generate asynchronously.
- **CLI-Launched Bare Binary Window Server Activation Policy**:
  - **Trap**: When a Swift executable without an `.app` bundle wrapper is launched directly from the CLI or automated test harness (`.build/arm64-apple-macosx/debug/MarginGraphApp`), macOS defaults the process activation policy to accessory or prohibited. The process starts, runs in the background, but never creates an entry in WindowServer or displays its `WindowGroup` window.
  - **Rule**: Always invoke `NSApplication.shared.setActivationPolicy(.regular)` inside the SwiftUI `App.init()` before the application finishes launching. This forces macOS to register the process as a standard GUI app with an active window and dock tile regardless of launch origin.
- **MindMap Search Architecture & Multi-Scope Note Filtering (`MindMapSearchMatcher`, `MindMapSearchBarView`)**:
  - **Trap**: Searching only card titles leaves users unable to locate notes created from PDF excerpts or comments where the title is blank or generic. Completely removing non-matching cards from the canvas tree destroys the topological structure of the mindmap, severing branches, parent-child connectors, and spatial memory.
  - **Rule**:
    1. **Multi-Scope Search Matcher (`MindMapSearchMatcher`)**: Support `.all` (Title & Content), `.title` (Title Only), and `.content` (Content Only). Perform case-insensitive localized searches across `title`, `notesText`, `highlightText`, `excerptSegments`, and `tags`, with automatic fallback to `highlightText` for untitled cards.
    2. **Single Workspace Toolbar Search Trigger & Keyboard Navigation**: Provide the search entry point on the top workspace header toolbar (`StudyWorkspaceHeaderView`) and via `⌘F` (`CommandMenu("Find")`). Avoid duplicate floating search pills on the canvas to prevent visual clutter and card occlusion.
    3. **Non-Destructive Graph Highlighting & Dimming**: Maintain graph integrity by retaining all nodes on canvas: dim non-matching cards to `opacity: 0.28` and non-matching connectors to `opacity: 0.18`. Frame matching cards with an accent blue ring (`lineWidth: 2.2`), and frame the active match with a prominent gold/amber halo (`lineWidth: 3.5`, orange shadow).
    4. **Debounced Viewport Navigation**: Debounce search jumps by 200ms (`scheduleMindMapSearchJump`) during text input to prevent canvas thrashing. Support `Enter` / `Shift+Enter`, stepper buttons, and a results popover (`list.bullet`) to cycle through matches, auto-centering the viewport (`cardIDToCenter`) and selecting the card (`model.select(card:)`) so the companion PDF reader simultaneously jumps to the referenced page.
    5. **Opaque Floating Header Pill**: The floating canvas layer selector (`mainMindMapHeader`) positioned over draggable graph nodes must use a fully opaque background with subtle borders (`Color(white: 0.99)`, 0.5pt stroke, shadow) rather than ultra-thin translucent materials to prevent underlying card text from bleeding through.
- **MindMap Card Multi-Paragraph Height Estimation and Docked Action Bar Spacing (`TreeLayout.estimatedCardHeight`, `MindMapCanvasView`)**:
  - **Trap**:
    1. **Naive Character Count Text Height Underestimation**: Estimating card height using character division (e.g. `(chars + 34) / 35 * 16.5`) assumes continuous single-line text flow. Multi-paragraph notes with blank lines (`\n\n`), markdown lists, or short lines incur full line heights (~17pt each) with zero character count contribution, underestimating note card height by 30–60+ pt. Downstream cards placed by column packing or child/sibling placement algorithms then overlap or touch edge-to-edge (0pt separation).
    2. **Docked Bottom Action Bar Expansion & Z-Index Obscuration**: When a card is selected in `MindMapCanvasView`, an action bar is docked at its bottom edge, expanding the card downwards by ~28pt. If canvas vertical spacing between cards is $\le 28\text{pt}$ (e.g. default `28.0` or `36.0`), or if sibling cards share default `zIndex(1)`, selecting the upper card causes its bottom toolbar to either collide with or be obscured underneath the card below it in the column.
  - **Rule**:
    1. **Native Text Layout Measurement with `NSAttributedString.boundingRect`**: In `TreeLayout.estimatedCardHeight`, measure text using native font geometry (`boundingRect(with:options:attributes:)` with `[.usesLineFragmentOrigin, .usesFontLeading]`, font size 11.5pt regular/bold, line spacing 2). In headless/non-AppKit environments, split on `\n` to measure explicit lines and paragraph breaks accurately.
    2. **Standard 56pt Vertical Spacing Margin**: Configure `TreeLayoutConfiguration.verticalSpacing = 56.0` and standardize all canvas column re-packing and dynamic card creation offsets on `TreeLayout.estimatedCardHeight(for: card, width: 220) + 56.0`. This guarantees clean 56pt physical separation between unselected cards and maintains a generous 28pt buffer ($56 - 28 = 28\text{pt}$) when the upper card is selected and expands downward with its 28pt docked action bar.
    3. **Selected Card Z-Index Elevation**: In `MindMapCanvasView`, assign `.zIndex(isCardSelected ? 60 : (isHovered ? 40 : 1))` so that when any card is selected, its entire container and docked bottom action bar render strictly above lower cards in the same column, guaranteeing complete visibility and hit-test accessibility.
- **Universal Native Zero-Dependency EBook Conversion Engine (`EBookConverter`)**:
  - **Trap**: Relying on external tools like Calibre (`ebook-convert`, which is >1.0 GB and GPLv3-licensed), Python (`pymupdf`), or Pandoc forces end-users to install third-party developer toolchains before opening ebooks, comics, or documents. On clean macOS systems without those packages, imports fail. Furthermore, converting diverse formats to PDF can strip document type identity, reducing all shelf badges to generic "PDF".
  - **Rule**:
    1. **Zero-Dependency Native Pipeline Across All Formats**: Support 16+ common ebook and document formats natively using built-in macOS frameworks (WebKit, PDFKit, AppKit, `/usr/bin/unzip`):
       - **EPUB**: Built-in `/usr/bin/unzip`, OPF/NCX XML parsing, and WebKit printing with interactive `PDFOutline` TOC.
       - **CBZ / CBR**: Unpack images using `/usr/bin/unzip`, naturally sort page names, and assemble a vector `PDFDocument` by appending `PDFPage(image:)` instances.
       - **FB2 / ZFB2**: Pure Swift `XMLParser` parsing metadata, hierarchical sections, and base64 embedded binary images (`<binary id="...">`) converted into styled HTML -> WebKit vector PDF.
       - **MOBI / PRC**: Pure Swift PalmDOC LZ77 decompressor (`decompressPalmDOC`) parsing PDB record offset headers and decoding LZ77 compressed byte streams into raw HTML -> WebKit vector PDF without external binaries.
       - **TXT / Text**: Multi-encoding fallback detection (UTF-8, UTF-16, Latin1, MacRoman), regex chapter detection (`Chapter \d+`, `Book \d+`, `第...章`), and styled typographic HTML -> WebKit vector PDF with `PDFOutline` TOC.
       - **Markdown (MD)**: Lightweight native Markdown to HTML converter supporting headers, bold/italic, code blocks, blockquotes, lists, and horizontal rules -> WebKit vector PDF.
       - **RTF / RTFD**: Native `NSAttributedString` parsing -> styled HTML -> WebKit vector PDF.
       - **HTML / WebArchive**: Direct WebKit rendering into vector PDF.
    2. **Format Identity Sidecars (`<md5>.format`)**: Converted files are stored in persistent storage as `<md5>.pdf`. Storing an adjacent `<md5>.format` file allows `Database.syncAvailableDocuments()` and the Document Shelf / Tab Bar to restore original document types (`comic`, `fb2`, `mobi`, `text`, `markdown`, `rtf`, `html`, `epub`) without losing format identity.
    3. **Thread-Safe WebKit Invocation**: Execute WebKit operations on `MainActor.assumeIsolated` and bridge outputs synchronously via `ThreadSafeBox` to ensure compatibility with background import queues.
    4. **Full Feature Parity**: By standardizing all ebook formats into vector PDFs on import, every ebook format inherits 100% of MarginGraph capabilities: precision text selection, selection cursor handles, mindmap card excerpting, jump targets, table of contents, bookmarks, search, and multi-document study tabs.
- **WebKit Local File Navigation & Symlink Resolution Trap in Headless Converters (`WebKitChapterRenderer`)**:
  - **Trap**:
    1. On macOS, `/var/folders/...` is a symbolic link pointing to `/private/var/folders/...`. When file enumerators (`FileManager.default.enumerator`) discover files inside temporary directories, they return canonical paths starting with `/private/var/folders/...`. If `webView.loadFileURL(fileURL, allowingReadAccessTo: tempDir)` is called with an unresolved `tempDir` (`/var/folders/...`), WebKit considers the file outside the permitted sandbox directory and immediately aborts navigation via `didFailProvisionalNavigation`.
    2. In `WKNavigationDelegate`, routing `didFail` or `didFailProvisionalNavigation` to the standard success completion handler that invokes `evaluateJavaScript(...)` causes silent deadlocks: because the web process never loaded a document, JavaScript evaluation errors out or never yields, and `webView.createPDF(...)` is never called. Any synchronous waiting loop (`runOnMainThread`) then stalls until the global timeout.
  - **Rule**:
    1. Always resolve symlinks on both target file and read access directory before invoking WebKit: `url.resolvingSymlinksInPath()` and `readAccessURL.resolvingSymlinksInPath()`.
    2. In `WKNavigationDelegate`, immediately dispatch `.failure(error)` on `didFail` and `didFailProvisionalNavigation`. Never attempt to evaluate JavaScript or create PDFs on an unnavigated web view.
    3. Guard all asynchronous WebKit render calls with a one-shot completion handler (`isCompleted` flag) and a 10.0-second safety timeout (`DispatchWorkItem`) to guarantee that `runOnMainThread` never deadlocks.
- **Comprehensive Zero-Dependency Format Expansion Architecture (`EBookConverter`)**:
  - **Rule**: Expand native format support to cover all common technical, office, and legacy document types without external package dependencies:
    - **Office & OpenDocument (`docx`, `doc`, `odt`)**: Leverage system `/usr/bin/textutil -convert html` and AppKit `NSAttributedString` to extract typography, tables, and formatting into vector PDFs.
    - **Comic Archives (`cbt`, `cbz`, `cbr`)**: Leverage built-in `/usr/bin/tar` (for `.cbt`) alongside `/usr/bin/unzip`, extracting images and ordering pages naturally (`localizedStandardCompare`) into multi-page `PDFDocument`s.
    - **Kindle & Palm Documents (`azw`, `azw3`, `kf8`, `pdb`)**: Parse Palm Database (`PDB`) headers, record lists, and PalmDOC LZ77 decompression streams. For KF8/AZW3, parse the mobi-header boundaries to extract HTML5 content, CSS styles, and chapter breaks (`<mbp:pagebreak/>`).
    - **Compiled HTML Help (`chm`)**: Detect `ITSF` magic bytes, extract embedded HTML documentation chapters directly using native stream regex parsing (with `extract_chmLib`/`7z` as transparent accelerators when present), wrap extracted chunks in standard HTML5 with UTF-8 meta charset, and render with hierarchical table of contents.
    - **Scanned DjVu Documents (`djvu`, `djv`)**: Detect `AT&T` / `FORM DJVU` magic bytes, extract OCR text layers from compressed `TXTz` (zlib) and `TX3t` chunks, and format extracted OCR text into readable vector pages (with `ddjvu` acceleration if available).
    - **Academic & Technical Markup (`tex`, `latex`, `adoc`, `asciidoc`, `org`, `rst`)**: Implement pure Swift AST parsers that extract document titles, authors, hierarchical section headers (`\section`, `==`, `*`, underlines), styled code blocks, quote callouts, and mathematical formulas into modern, beautifully styled academic typography converted to vector PDF via WebKit with full `PDFOutline` bookmarks.
- **Thumbnail Generation for Converted EBooks & Format Identity Sidecars (`docType` vs `.pdf` extension)**:
  - **Trap**: When documents are converted by `EBookConverter` into persistent PDFs, their shelf metadata is assigned `docType = "epub"`, `"docx"`, `"odt"`, `"comic"`, etc., but the physical file on disk is `<md5>.pdf`. In `DocumentShelfView.generateCoverThumbnail`, checking `else if docType == "pdf" || MediaDocumentHelper.isEBook(url: url)` failed on both clauses because `docType != "pdf"` and `url.pathExtension == "pdf"` (`isEBook` returned `false` because it only checked original non-PDF extensions like `.epub`, `.docx`). As a result, all converted ebooks (including EPUB books with rich cover images) fell through to `return nil` without rendering thumbnails.
  - **Rule**: In `generateCoverThumbnail`, whenever `docType != "audio"`, directly check if `url.pathExtension.lowercased() == "pdf"` or if `url` is a PDF file on disk. If so, immediately load page 0 thumbnail via `PDFDocument(url: url)?.page(at: 0)`. If the file on disk is an unconverted source ebook (`MediaDocumentHelper.isEBook`), lazily call `EBookConverter.shared.ensureConvertedPDF(for: url)` before generating the PDF page thumbnail. Never assume that a document with `docType == "epub"` or `"odt"` has a non-PDF extension on disk.
- **Converter Sandbox Isolation in Unit Tests (`customDocumentsDirectory`)**:
  - **Trap**: `EBookConverter.documentsDirectory()` was hardcoded to `FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask).first!.appendingPathComponent("MarginGraph/Documents")`. Running `EBookConverterTests` converted test archives into the user's permanent documents directory with varying UUIDs and timestamps, leaving duplicate copies of test books (`OpenDoc`, `TestComic`, `SpiderHero`, `QuantumComputing`) in the user's live library.
  - **Rule**: Expose a sandboxing hook `public nonisolated(unsafe) static var customDocumentsDirectory: URL? = nil` in `EBookConverter`. In unit test suites (`EBookConverterTests.setUpWithError()`), divert `customDocumentsDirectory` to an isolated subfolder in `FileManager.default.temporaryDirectory`, and purge it in `tearDownWithError()`. Never allow automated tests to write synthetic or test artifacts into `~/Library/Application Support/MarginGraph/`.
- **Same-Folder Same-Title Document Deduplication & Database Invariants (`Database+Documents.swift`, `insertDocument`)**:
  - **Trap**: Documents were previously indexed and inserted using `INSERT OR REPLACE INTO documents` keyed only by `id` or `file_path`. If different content hashes or mock test runs generated documents with different MD5s but the exact same title in the same folder, duplicate shelf cards accumulated indefinitely without restriction (e.g. six "TestComic"s or two "OpenDoc"s).
  - **Rule**:
    1. **Same-Folder Same-Title Deduplication Pass**: In `Database.syncAvailableDocuments()`, group all documents by `(folderId, title.trimmingCharacters().lowercased())`. For any group with $> 1$ document, pick the authoritative document (prioritizing records with cards, topics, physical existence on disk, and highest page count), but only retire duplicate rows with no cards or notebook references. Distinct revisions still used by another notebook must remain separate. Explicit Replace uses the catalog-retirement rule below and preserves source files.
    2. **Discovery & Insertion Prevention**: In folder scanning (`scanDirectoryForDocuments`) and `insertDocument(doc:)`, query existing documents in the folder. If a document with the same normalized title already exists, prevent inserting a duplicate record; update or merge the existing document's ID, MD5, and file path instead.
- **Immutable URI Mode for Network / SMB SQLite Databases (`SQLITE_OPEN_URI` + `file:<path>?immutable=1`)**:
  - **Trap**: Opening SQLite databases located on SMB / network shares (such as `/Volumes/omv/.../MarginNotes.sqlite` or `.marginbackupall`) using standard flags `sqlite3_open_v2(..., SQLITE_OPEN_READONLY, nil)` fails with `SQLITE_CANTOPEN` (code 14) or locking errors if WAL (`write-ahead logging`) mode was enabled when the database was written. SMB network file systems do not support the POSIX shared-memory primitives (`shm`) required for WAL index coordination, preventing the file from opening even in read-only mode.
  - **Rule**: Always enable URI handling via `SQLITE_OPEN_URI | SQLITE_OPEN_READONLY` and append `?immutable=1` (e.g. `file:\(resolvedPath)?immutable=1`) when opening external or network databases in `MarginNoteImporter`. The `immutable=1` query parameter tells SQLite that the database file is stored on read-only media and cannot change, bypassing WAL shared-memory coordination, lock files, and journal recovery completely.
- **In-Place External Database & Backup Architecture (`copyDocuments: false`, `MediaStorage.fallbackDirectories`)**:
  - **Trap**: Attempting to copy hundreds of large PDF/EPUB documents (tens of gigabytes) and tens of thousands of image attachments from external network backups into the local Application Support directory stalls the application for minutes/hours, exhausts local disk space, and violates the requirement of not duplicating external files.
  - **Rule**:
    1. Support in-place document referencing (`copyDocuments: false`) in `MarginNoteImporter`: resolve paths directly within the backup root or subfolders (`dir/fileName` and `dir/ZPATH/fileName`), saving the direct file path into SQLite without copying files.
    2. Zero local media copying (`copyMedia: false`): Configure `MediaStorage.fallbackDirectories` with external media directories (e.g. `MarginNotes.sqlite.files`). `loadImage(hash:)` and `imageURL(hash:)` check fallback directories directly on demand without duplicating files locally.
    3. Isolated Database Caching: Full CoreData SQLite import across SMB is network I/O bound (~30s for 18k cards). Cache the parsed MarginGraph SQLite database locally in `Application Support/MarginGraph/ExternalDatabases/<backupName>.sqlite`. Subsequent opens load in under 0.5s while leaving the default library (`MarginGraph.sqlite`) completely untouched. Provide seamless switching via File Menu ("Open MarginNote Database or Backup...", "Switch to Default Library", "Open Recent Library") and the Document toolbar’s Manage Libraries sheet. Keep library identity and default status in the manager. A persistent external database banner duplicates the toolbar and takes space from every shelf and reader. Verify with a disposable external copy of the testing library.
- **Bare macOS AppKit Binary CLI Arguments Interception by `NSDocumentController` vs `WindowGroup`**:
  - **Trap**: When launching an unbundled macOS binary (`.build/.../debug/MarginGraphApp <filePath>`) from the command line, AppKit's `NSDocumentController` automatically intercepts any command-line arguments as files to open. Without an `Info.plist` declaring document types or a custom `NSDocument` subclass, `NSDocumentController.openDocument(...)` encounters an error, suppresses SwiftUI's default window creation (`count of windows == 0`), and leaves the app running invisibly in the background.
  - **Rule**: Bare binaries must be launched without path arguments (`./MarginGraphApp`). Documents and backup libraries should be opened through standard AppKit/SwiftUI mechanisms: File Menu (`⌘⇧O`), "Open Recent Library", drag-and-drop, or in-app buttons.
- **Sidebar Action Card Popovers & Modal Presentation from Dismissing Popovers (`SidebarActionCardView`, `MarginNoteSidebar`)**:
  - **Trap 1**: Calling synchronous modal dialogs (such as `NSOpenPanel.runModal()`) directly inside a SwiftUI button action that simultaneously toggles `@State isShowingPopover = false` can block popover dismissal, freeze UI responsiveness, or trap key responder focus inside an un-dismissed popover window.
  - **Trap 2**: Sizing popovers with insufficient width (e.g. 270pt) when menu items have descriptive actions like `"Open MarginNote Database or Backup…"` with icons and chevron badges leads to ugly text truncation (`"Open MarginNote Database or..."`).
  - **Trap 3 (Window Boundary Overflow with AppKit `NSPopover`)**: SwiftUI's `.popover` creates a separate AppKit `NSPopoverWindow` panel that is constrained only to the *screen's* visible frame, NOT the parent `NSWindow`'s boundary. Attaching `.popover` to edge controls (like the ellipsis button at the bottom of the sidebar) vertically centers the popover on the button, causing 50-70pt of the popover to hang outside the bottom border of the program window into the desktop.
  - **Rule**:
    1. For controls fixed at the window's edge (such as bottom sidebar actions), do not use AppKit `.popover`. Instead, render an in-window floating action card in the application's root `ZStack(alignment: .bottomLeading)` (`.zIndex(600)`), padded with `.padding(.leading, sidebarWidth + 6).padding(.bottom, 16)`. This guarantees the popup stays 100% within the program window boundary across all window sizes, screen resolutions, and positions.
    2. Provide an invisible backdrop (`Color.black.opacity(0.001).ignoresSafeArea()`) with `.onTapGesture` to dismiss on outside click, and attach `.onExitCommand` to handle Escape dismissal.
    3. Size sidebar action cards with adequate width buffer (`.frame(width: 335)`) and `.lineLimit(1)` so full item labels display cleanly without clipping.
    4. Dismiss the menu first (`isShowingSidebarMenu = false`), then dispatch modal presentation actions asynchronously on the next runloop turn via `DispatchQueue.main.async { onAction() }` so the menu is dismissed before AppKit presents modal sheets or file picker panels.
    5. Maintain consistent design language matching `DocumentActionCardView`: standard icon sizing (`16pt` frame width, `12pt` font), hover highlight (`Color.secondary.opacity(0.12)` in `RoundedRectangle(cornerRadius: 5)`), and clear hierarchical sections with subtle dividers.
- **External MarginNote Backup Import: Folder Hierarchy Preservation & Reader Topic Selection (`MarginNoteImporter`, `openDocumentInReader`)**:
  - **Trap 1 (Lost Course / Video Folder Structures)**:
    In MarginNote backups (`.marginbackupall`), multimedia lecture files and documents are stored in structured subfolders on disk (e.g. `Stanford CS230 Deep Learning/`, `tom_mitchell_machine_learning/`), recorded in `ZBOOK.ZPATH`. Previous import routines discarded `ZPATH` and flattened all documents into the root shelf (`folderId = nil`), wiping out the user's nested course organization.
  - **Trap 2 (Blank MindMap Canvas on PDF Document Open)**:
    MarginNote library databases contain two topics for each document: (1) a 0-card placeholder topic created by the MarginNote document reader, and (2) the actual study notebook topic containing tens to hundreds of note cards. When opening a document in reader mode, naive topic lookup (`topics.first(where: { $0.bookMD5List.contains(doc.md5) })`) frequently matched the 0-card reading placeholder first, opening an empty MindMap split view despite hundreds of existing cards in SQLite.
  - **Rule**:
    1. **Folder Hierarchy Extraction & Preservation**:
       During external backup and folder imports in `MarginNoteImporter`, inspect `ZBOOK.ZPATH` as well as relative filesystem subdirectory paths. Automatically synthesize `DocumentFolder` records for each unique path, assign `doc.folderId = folder.id`, and insert them via `database.insertFolder()`. Provide automatic folder repair in `Database.syncAvailableDocuments()`.
    2. **Candidate Topic Prioritization with Cards**:
       In `openDocumentInReader(document:)`, collect all candidate topics via `topic.bookMD5List`, `Database.topicIDsForCardBookMD5`, and normalized title matching. Always prioritize candidates that have cards (`cardCounts[topic.id] > 0`), selecting the notebook with the maximum card count (`candidatesWithCards.max(by: { cardCounts[$0.id] < cardCounts[$1.id] })`). Fall back to 0-card topics only when no card-bearing notebooks exist.
    3. **Indexed Reverse Card MD5 Lookup**:
       Maintain an index `CREATE INDEX IF NOT EXISTS idx_cards_book_md5 ON cards(book_md5)` in SQLite. Querying `SELECT DISTINCT topic_id FROM cards WHERE book_md5 = ? ...` provides instant $O(1)$ lookup from a document's hash to all notebooks containing its excerpts, avoiding full table scans across tens of thousands of cards.
- **Process Pipe Buffer Deadlock & Subprocess Execution (`Process`, `Pipe`, `readDataToEndOfFile`)**:
  - **Trap**: When launching a subprocess using Swift `Process()` and attaching a `Pipe()` to `standardOutput`, calling `process.waitUntilExit()` BEFORE reading `pipe.fileHandleForReading.readDataToEndOfFile()` causes an immediate permanent deadlock if the command's stdout output exceeds the macOS kernel pipe buffer size (typically 64KB). The child process blocks trying to write to the full pipe buffer, while the parent thread blocks waiting for the child to exit.
  - **Rule**:
    1. Always read pipe data (`pipe.fileHandleForReading.readDataToEndOfFile()`) BEFORE calling `process.waitUntilExit()`. This drains the OS pipe buffer in real time as data arrives and unblocks the child process.
    2. Always attach a watchdog timer (e.g. `DispatchSource.makeTimerSource` with a 5s deadline) that terminates `process` if it exceeds expected execution time to eliminate any chance of the thread hanging indefinitely.
- **PDF Thumbnail Rendering: `.cropBox` vs `.mediaBox` (`PDFPage.thumbnail(of:for:)`)**:
  - **Trap**: In PDF specifications, `MediaBox` defines the physical medium boundary (e.g., an untrimmed two-page spread or publisher imposition sheet, such as 1234.5x870 pt for a book cover with spine and back cover), while `CropBox` defines the intended display region (e.g., the 503x739 pt front cover). Using `page.thumbnail(of: size, for: .mediaBox)` for document covers renders the entire imposition sheet, resulting in a tiny, squished cover offset to the right with a large blank gap on the left (as observed on *Chapman & Hall_CRC Machine Learning*).
  - **Rule**: Always render document thumbnails using `for: .cropBox` (`let box: PDFDisplayBox = (page.bounds(for: .cropBox).width > 0 && page.bounds(for: .cropBox).height > 0) ? .cropBox : .mediaBox`). Never use `.mediaBox` unconditionally for shelf cover previews.
- **Native EPUB Cover Art Extraction vs WebKit HTML-to-PDF Conversion**:
  - **Trap**: Converting EPUB cover documents (`01_Cover.xhtml`) via WebKit to PDF applies browser styling (such as viewport scales, default margins, and unconstrained wrapper `<div>`s with `height: 95vh`), causing the cover image to render as a miniature postage-stamp graphic centered in an empty white PDF canvas. Generating a PDF thumbnail from that page shrinks the image twice, producing tiny unreadable shelf covers.
  - **Rule**:
    1. Implement native EPUB cover extraction (`MediaDocumentHelper.extractEPUBCoverImage(url:)`): inspect `container.xml` -> OPF manifest for EPUB 3 `properties="cover-image"`, EPUB 2 `<meta name="cover" content="...">` (resolving both manifest IDs and direct relative paths), `<item id="cover">`, guide `<reference type="cover">`, and cover image fallbacks.
    2. Extract the original high-resolution JPEG/PNG artwork directly from the EPUB ZIP archive via `/usr/bin/unzip -p` in under 250ms without invoking WebKit or PDFKit conversions.
    3. Persist extracted covers into `Application Support/MarginGraph/Thumbnails/epub_<md5>.jpg` and cache in memory via `coverThumbnailCache` (`NSCache`), giving sub-millisecond shelf rendering on subsequent visits.
- **External Library Discovery & Default Storage Isolation (`syncAvailableDocuments(libraryRoot:)`)**:
  - **Trap**: In `Database.syncAvailableDocuments()`, scanning the default `~/Library/Application Support/MarginGraph/Documents` directory unconditionally causes sample and default library books (such as *Scarlet*, *OpenDoc*, *MobiBook*) to be inserted into external backup databases when opened, polluting the external library shelf.
  - **Rule**:
    1. When an external library is opened (`libraryRoot != nil`), strictly limit document discovery search paths to `[libraryRoot] + additionalSearchPaths`. Never add the default `MarginGraph/Documents` folder.
    2. In step 1 of `syncAvailableDocuments()`, when `libraryRoot != nil`, actively purge any records in `documents` whose `filePath` points inside the default Application Support documents directory.
- **EPUB Typography, Font Normalization & Reflowable Document Dimensions (`EBookConverter`, PyMuPDF, WebKit)**:
  - **Trap (Bloated / Unstable EPUB Font Sizes & Viewport Scaling)**:
    1. By default, PyMuPDF (`doc.convert_to_pdf()`) defaults to a tiny `400 x 600 pt` viewport.
    2. When publisher stylesheets include explicit pixel/point font rules (e.g. `Style01.css` specifying `p { font-size: 18px; }`), PyMuPDF renders body text at `18.0 pt` on the 400pt-wide canvas.
    3. In `MarginGraphApp`, the split-pane PDF reader scales the 400pt page to fit the ~750-800pt viewer pane (`autoScales = true`), magnifying the 18pt font by ~1.9x into an enormous ~34pt visual appearance on screen with only 3–5 words per line and ballooning page counts (e.g. Autotools ballooned to 1,815 pages).
    4. Conversely, EPUBs without explicit CSS font overrides fell back to 10–11pt, producing severe font size instability across different EPUB titles.
    5. Calling `doc.layout(..., fontsize=11)` alone does NOT override publisher CSS font rules because element-level selectors (`p { font-size: 18px }`) take precedence over the layout base font.
  - **Rule**:
    1. **Universal CSS Normalization**:
       Inject standardizing CSS targeting `body, p, div, li, a, td, th` with `font-size: 11pt !important; line-height: 1.45 !important;`. Provide proportional heading scales (`h1: 20pt`, `h2: 16pt`, `h3: 13.5pt`, `h4: 12pt`, `h5/h6: 11pt`), monospace code styling (`code, pre: 9.5pt !important; white-space: pre-wrap !important`), proportional annotations (`small: 9pt`, `sup/sub: 8pt`), and responsive images (`img: max-width: 100% !important; height: auto !important`).
    2. **PyMuPDF Engine**:
       For all reflowable documents (`getattr(doc, 'is_refl', getattr(doc, 'is_reflowable', False))`), apply custom CSS via `doc.apply_css(css, append=True)` and set standard A4 paper dimensions via `doc.layout(width=595, height=842, fontsize=11)`. Standard A4 (595pt width) matches desktop split-pane aspect ratios (zoom scale ~1.1x–1.3x) and guarantees consistent ~12–16 words per line.
    3. **Native WebKit Engine**:
       Inject the identical normalizing CSS into `WKWebViewConfiguration` via `WKUserScript(source: ..., injectionTime: .atDocumentEnd)` and reinforce it during `webView(_:didFinish:)`. Render PDF pages with standard A4 bounds (`width: 595, height: max(842, scrollHeight)`).
    4. **Subprocess Pipe Deadlock & MuPDF Error Suppression**:
       Suppress MuPDF C-level warnings via `pymupdf.TOOLS.mupdf_display_errors(False)` and `pymupdf.TOOLS.mupdf_display_warnings(False)`. When invoking Python via `Process()`, always drain `errorPipe` asynchronously in a background queue before calling `process.waitUntilExit()`.
    5. **Layout Versioning & Cache Invalidation (`layout_ver`)**:
       Persist a layout version sidecar (`<md5>.layout_ver = "v2_std_font"`). In `ensureConvertedPDF`, check if reflowable documents have a matching `layout_ver`. If the sidecar is missing or outdated, automatically remove the stale PDF and re-convert, ensuring users immediately enjoy standardized fonts without needing to manually clear caches.



- The Mac shelf imports ebooks from a main-actor task. A synchronous WebKit
  conversion there can time out while the same file passes converter tests.
  Prepare the managed source and PDF on a background task, keep the main
  queue available for WebKit, and check the destination library and notebook
  before inserting. Exercise the normal file picker with an uncached book.

- Resolve the ebook working directory before creating chapter URLs. On
  physical iOS devices WebKit can reject a chapter spelled with a different
  filesystem alias than its read-access directory. Simulator imports can
  still pass. Verify a real chapter jump on a device.
- Key retained book originals by the document's format and UUID. Transfer
  the active PDF alongside the original so existing highlights keep their
  page coordinates. Check both the digest and the format when attaching an
  original, since the same bytes can be either Markdown or plain text.

- FictionBook sections can contain more prose after a nested section.
  Emit each run in reading order and point the contents entry to the first
  page for that section. Resolve embedded illustrations by XML ID and
  assign local filenames independently. Keep compressed originals as
  `.zfb2` during staging, moves and transfers, including inputs originally
  named `.fb2.zip`. A portable catalog uses `fb2` for either representation.

- **Custom Typography Controls & Variant Caching for Reflowable eBooks (`TypographyOptions`, `EBookConverter`)**:
  - **Baseline Font Size Selection**:
    Analysis of standard professional digital book PDFs (e.g. *How to Take Smart Notes*, *Save the Cat!*) demonstrates that body text renders at ~14.4–15.0 pt on US Letter / A4 width pages. Setting baseline reflowable eBook body font size to 15.0 pt provides optimal desktop split-view readability (~10–12 words / 55–65 characters per line). Headings scale proportionally (`h1: 26pt`, `h2: 21pt`, `h3: 18pt`, `h4: 16pt`, `h5/h6: 15pt`), code blocks at `13pt`, and line-height defaults to `1.50`.
  - **Multi-Setting Variant Caching**:
    Store re-rendered reflowable PDFs using deterministic cache keys (`<md5>_<cacheKey>.pdf`, e.g. `<md5>_v3_fs18_ls1.50_system.pdf`) alongside the active `<md5>.pdf`. When the user switches between previously selected font sizes or styles, copy from the cached variant instantly (<10ms) without re-running PyMuPDF or WebKit re-conversion.
  - **Source File Path Sidecars (`.source_path`)**:
    MarginNote library databases store the converted PDF path (`.../<md5>.pdf`) in `document.filePath`. To enable dynamic re-conversion with new typography preferences, write a `.source_path` sidecar alongside `<md5>.pdf` containing the absolute path of the original `.epub`/`.mobi` file. `MediaDocumentHelper.resolveSourceURL` and `PDFDocumentManager` resolve the original reflowable source file from this sidecar.
  - **Proportional Reading Position Preservation**:
    When font size or line spacing changes, the total page count shifts. Preserve the user's reading position across reflow re-renders by calculating proportional progress (`Double(currentPage) / Double(oldTotalPages)`), re-converting, and restoring `newPageIndex = Int(round(progress * Double(newTotalPages)))`.

- **In-Window Popovers vs Native AppKit NSPopover Boundary Overflow (`InWindowPopoverContainer`)**:
  - **Trap (Popover Exceeding Program Boundary)**:
    Using native SwiftUI `.popover(isPresented:arrowEdge:)` creates an AppKit `NSPopover` in a separate floating window. When attached to toolbar buttons positioned near the edge of a pane or window (such as the `"textformat.size"` `AA` button on the far right of the PDF toolbar), AppKit attempts to center the popover horizontally on the anchor button. When the button is closer to the window border than half the popover width, the popover card bleeds outside the boundary of the application window, obscuring external apps or clipping outside display bounds.
  - **Rule**:
    1. **Never use native `.popover(isPresented:)` for edge-adjacent toolbar buttons**:
       Always host toolbar popovers (TOC, Bookmarks, Reading Appearance / Typography) inside `InWindowPopoverContainer`.
    2. **Anchor Geometry & Clamping**:
       Record the button's bounds via `GeometryReader` into `PDFToolbarButtonFrameKey.self` preference key. In the container overlay, `InWindowPopoverContainer` computes:
       `let effectiveWidth = min(popoverWidth, max(180, containerWidth - margin * 2))`
       `let left = max(margin, min(idealLeft, containerWidth - effectiveWidth - margin))`
       This mathematically guarantees that the popover card is strictly confined within `[margin, containerWidth - effectiveWidth - margin]`.
    3. **Dynamic Pointer Arrow Alignment**:
       `PopoverBubbleShape(arrowX: anchorFrame.midX - left)` dynamically shifts the arrow along the top edge of the card to point directly at the button's center, even when the card itself is clamped at the window edge.
    4. **Responsive Content Width**:
       Specify `.frame(maxWidth: popoverWidth)` rather than a fixed `.frame(width: popoverWidth)` on popover content views (like `TypographySettingsPopoverView`) so the view gracefully adapts if the container or split pane is resized narrower than the default width.

- **Mandatory Boundary Containment for All Buttons, Menus & Dropdowns (`NSMenu` / `Menu` Trailing Edge Overflow)**:
  - **Trap (Native AppKit `Menu` / `NSMenu` Bleeding Past Window Edge)**:
    SwiftUI's `Menu` on macOS wraps AppKit's `NSMenu` / `NSPopUpButton`. By default, AppKit anchors the popup menu to the button's leading edge (`minX`) and expands downwards and to the right. SwiftUI provides no alignment API (such as trailing edge alignment) for `Menu`. When a `Menu` is attached to a button situated near the trailing edge of a toolbar, header, or pane (such as the `"..."` Document Options button), the menu card extends 100–160pt beyond the right edge of the program window, visually breaking containment, clipping on display edges, and obscuring other desktop applications.
  - **Rule**:
    1. **Mandatory Check Whenever Modifying or Adding Any Button, Menu, Popover, or Dropdown**:
       Before declaring any task complete that touches a button, menu, dropdown, or popover, agents MUST verify and guarantee that all openable UI elements stay strictly within the program window boundaries.
    2. **Never Use Native SwiftUI `Menu` Near Trailing Pane or Window Edges**:
       Replace edge-aligned `Menu` controls with standard SwiftUI `Button` triggers that present custom popover cards hosted inside `InWindowPopoverContainer` (such as `DocumentOptionsMenuView`).
    3. **Window Clamping & Arrow Alignment**:
       By capturing the button's frame in `.named("PDFContainerSpace")` and hosting within `InWindowPopoverContainer`, the menu is strictly clamped within `[margin, containerWidth - effectiveWidth - margin]`, while the arrow tip automatically shifts to point at the button's center.
    4. **Interactive Live Testing Verification**:
       You MUST launch the app (`.build/arm64-apple-macosx/debug/MarginGraphApp`), click every newly added or modified button/menu, capture screenshots, and verify visually that no dropdown, popover, or menu extends past the program window boundary.

- **High-Performance SQLite Initialization & FTS Search Indexing (`PRAGMA user_version`)**:
  - **Trap**:
    Calling `INSERT INTO cards_fts(cards_fts) VALUES('rebuild');` on every database connection open forces SQLite to scan every note card and re-tokenize all text content into the full-text search index. In libraries with 15,000+ cards, this rebuild alone took ~0.85s on every startup or library switch. In addition, re-running multiple `CREATE TABLE IF NOT EXISTS`, `CREATE INDEX IF NOT EXISTS`, and column PRAGMAs on every connection creates unnecessary I/O overhead.
  - **Rule**:
    1. **Guard Schema Creation with `PRAGMA user_version`**:
       On `Database.init`, query `PRAGMA user_version;`. If `version >= currentSchemaVersion` (e.g. `3`), return immediately without executing DDL statements, PRAGMA checks, or FTS rebuilds.
    2. **Initial Setup Only**:
       Only rebuild FTS5 or run table creation when `version == 0` (fresh database). Triggers (`cards_ai`, `cards_ad`, `cards_au`) keep the FTS index automatically synchronized for all subsequent inserts, updates, and deletes.
    3. **Benchmark Impact**:
       Dropping redundant schema validation and FTS rebuilds reduces `Database.init` from **0.849s down to 0.001s (over 800x speedup)**.

- **Network Share (SMB/NFS) Directory Traversal & Document Discovery Optimization**:
  - **Trap**:
    Using `FileManager.default.enumerator` without directory pruning across network drives (e.g. `/Volumes/omv/...`) causes the enumerator to recurse into thousands of internal resource files (e.g. `MarginNotes.sqlite.files` containing 3,800+ sidecar images and temporary files). Every file stat over SMB incurs high roundtrip network latency. Furthermore, querying SQLite inside the loop for every file path turns directory scanning into an $O(N)$ network and database bottleneck taking 3–6 seconds.
  - **Rule**:
    1. **Prune Non-Document Subtrees (`skipDescendants()`)**:
       Inspect directories during enumeration with `resourceValues(forKeys: [.isDirectoryKey])`. If the folder is an internal cache/files directory (e.g. `MarginNotes.sqlite.files`, `files`, `.git`, `.marginnotes`, `.marginpkg`), call `enumerator.skipDescendants()` immediately.
    2. **In-Memory Set Membership Filtering**:
       Pre-fetch all existing document `filePath` and `md5` values into `Set<String>` collections (`existingPaths`, `existingMD5s`) before starting directory enumeration. Checking `existingPaths.contains(fileURL.path)` in memory allows skipping already registered files in sub-microsecond time with zero filesystem or database queries.
    3. **Benchmark Impact**:
       Directory enumeration and document discovery drops from **2.768s to 0.307s (9x speedup)**.

- **Grouped Metadata Queries & Batched Transactions in Maintenance Passes (`repairTopicBookMD5Lists`)**:
  - **Trap**:
    In maintenance functions like `repairTopicBookMD5Lists`, running `cardsForTopic(id: topic.id)` inside a loop across 400+ topics executes 400+ individual SQL queries, instantiates 15,000+ full `NoteCard` Swift structs, re-normalizes strings for every topic-document pair ($438 \times 36$ comparisons), and executes un-batched `updateTopic` queries that each trigger an SQLite transaction and disk sync.
  - **Rule**:
    1. **Single Grouped Query**:
       Query card associations in a single statement: `SELECT topic_id, book_md5 FROM cards WHERE book_md5 IS NOT NULL AND book_md5 != '' GROUP BY topic_id, book_md5`. This constructs the entire topic-to-book mapping in one SQL query (~3ms).
    2. **Precomputed Normalized Strings**:
       Pre-normalize document titles and filenames into a lightweight struct (`PreparedDoc(md5, lowerTitle, lowerFileName)`) before the loop. Perform exact dictionary lookups first (`docByMD5[cmd5]`), falling back to prefix matching only when needed.
    3. **Batch Mutations with Transactions**:
       Collect all modified topics in a list (`topicsToUpdate`) and commit them inside a single `db.transaction { ... }`.
    4. **Benchmark Impact**:
       Topic book repair time drops from **1.016s to 0.161s (6x speedup)**.

- **Instant Cached-Open & Decoupled Background Document Sync**:
  - **Trap**:
    Synchronously running document discovery and database repair passes on the `@MainActor` thread during `openMarginNoteBackup` blocks the user interface with a progress modal or spinning beachball, even when the user has already opened the backup previously and all data is cached.
  - **Rule**:
    1. **Instant UI Activation for Cached Databases**:
       If `cacheDbURL` already exists, immediately assign `self.database = newDb`, register media fallback directories, reset workspace, reload library, and dismiss `isOpeningDatabase = false`. The library displays in under **25ms**.
    2. **Asynchronous Background Sync**:
       Dispatch `syncAvailableDocuments(libraryRoot: backupDir)` to `Task.detached(priority: .utility)`. Upon completion, hop back to `@MainActor` to call `reloadLibrary()` only if `self.activeDatabaseURL == backupDir`. The user experiences zero lag or modal interruption.

- **MarginNote Synthetic Document Root Card Detection & MindLinks Reachability Pruning**:
  - **Trap**:
    In MarginNote external libraries (`MarginNotes.sqlite`, `.marginnotes`, `.marginbackupall`, and `.marginpkg`), MarginNote creates a synthetic "document note card" representing the document itself as the parent/ancestor of all other note cards in the topic. This card has empty highlight text, empty notes text, empty highlight rects, no start page, and no highlight pic hash. In MarginNote's underlying database, parent-child mindmap hierarchy is frequently stored in `ZMINDLINKS` (pipe-delimited child IDs) rather than `ZGROUPNOTEID`. Displaying this synthetic root card clutters the mindmap by wrapping all actual user note cards under a redundant document container card.
  - **Rule**:
    1. **Strict Synthetic Card Detection Invariants**:
       Identify the synthetic document root card using `NoteCard.filterMarginNoteDocumentRootCard(from:)`:
       - Must be a candidate root: `card.groupNoteId == nil`.
       - Must be strictly synthetic: `card.highlightText.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty`, `card.notesText.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty`, `card.highlightRects.isEmpty`, `card.startPage == nil`, `card.highlightPicHash == nil`.
       - Structural reachability validation:
         - *Hierarchy via `groupNoteId`*: Card is the sole root and its descendants count equals `cards.count - 1`.
         - *Hierarchy via `mindLinks`*: BFS reachability traversal through `mindLinks` reaches $\ge 80\%$ of all other cards, and no other card links to it (`isTargetOfOther == false`).
    2. **Child Card Promotion & Reference Pruning**:
       - When the synthetic document root card is excluded, promote all its direct children (`groupNoteId == rootCard.id`) to roots (`groupNoteId = nil`).
       - Prune links (`mindLinks`) and review items referencing the removed card.
    3. **Strict Scope Limitation**:
       - ONLY apply this filtering to MarginNote libraries, `.marginbackupall`, and `.marginpkg` import (guarded by `isExternalDatabase == true` or inside the MarginNote importer).
       - NEVER filter user-created root note cards (cards with text, excerpts, or page coordinates).
       - NEVER apply this filtering to native MarginGraph notebooks.
- **MarginNote `ZMEDIA` Binary Plist Image Storage & Dynamic Fallback Media Resolution**:
  - **Trap**:
    In MarginNote libraries and `.marginbackupall` backups, rectangular / area / lasso excerpts (frequent in math, code, engineering, and science notebooks like Chapman & Hall ML) store `ZHIGHLIGHT_TEXT = NULL`, `ZNOTETITLE = NULL`, and `ZNOTES_TEXT = ""` while populating `ZHIGHLIGHT_PIC` (media hash) and `ZHIGHLIGHTS` (page coordinates).
    1. **Loose Files vs Database Storage**: Out of thousands of excerpt images, the vast majority (e.g. 1,800+ of 2,500+) are stored exclusively in the CoreData SQLite database table `ZMEDIA.ZDATA`, rather than as loose files in `MarginNotes.sqlite.files`.
    2. **`bplist00` NSKeyedArchiver Serialization**: MarginNote wraps raw image bytes in an Apple `NSKeyedArchiver` binary property list (`bplist00`). Passing raw `ZMEDIA.ZDATA` to `NSImage(data:)` fails completely because `NSImage` cannot decode binary plists.
    3. **Blank Cards in MindMap**: If `card.title`, `card.highlightText`, and `card.notesText` are empty and `thumbnail` fails to load, `CardNodeView` rendered as an empty cream box with "Untitled Note", concealing the excerpt entirely.
  - **Rule**:
    1. **Universal Image Extraction (`extractImageData(from:)`)**:
       Inspect blob magic bytes (`PNG`, `JPEG`, `GIF`, `TIFF`, `HEIC/AVIF`). If the payload starts with `bplist00`, parse the property list via `PropertyListSerialization` and extract the image `Data` object from the `$objects` array by validating inner magic bytes.
    2. **Thread-Safe SQLite Database Fallback in `MediaStorage`**:
       Configure `MediaStorage.fallbackDatabaseURL`. In `loadImage(hash:)`, if the file is not found in the local disk cache or fallback directories, query `SELECT ZDATA FROM ZMEDIA WHERE ZMD5 = ?` from the external SQLite database (using a thread-safe connection queue with `?immutable=1`). Unpack using `extractImageData` and populate memory cache (`NSCache<NSString, NSData>`).
    3. **MindMap Card Node Visual Rendering**:
       In `CardNodeView`, prioritize visual excerpt display: if `thumbnail != nil` (`hasImage`), display the visual crop in the card body with user notes (`notesText`) below it. Only show extracted text when `hasExcerpt && !hasImage`. Guard the "Untitled Note" fallback header behind `!hasExcerpt && !hasNotes && !hasImage`.
    4. **PDF Text Backfill for Search & SRS**:
       When area excerpt cards have empty `highlightText` but valid `highlightRects` and associated PDF documents, extract text from `PDFDocument` selections at `card.highlightRects` (both at import time and lazily upon topic load) and batch-update cards in SQLite. This ensures FTS5 full-text search, SRS review decks, and plain-text export function seamlessly for rectangular highlights.

- **`.marginbackupall` UTI Type & `NSOpenPanel` Package Selection Trap**:
  - **Trap**:
    MarginNote backup bundles (`.marginbackupall`) are package directories declared under UTI `com.qreader.marginnote.marginbackupall`. In Apple Uniform Type Identifiers, this conforms to `com.apple.package` (`UTType.package`), NOT `.folder`.
    When configuring `NSOpenPanel.allowedContentTypes = [.folder]`, macOS greys out `.marginbackupall` bundles in the file picker, preventing users from opening external backups.
  - **Rule**:
    In file pickers opening MarginNote databases or backups, always include:
    `[UTType.package, UTType.folder, UTType.database, UTType.sqlite3, UTType("com.qreader.marginnote.marginbackupall"), UTType("com.qreader.marginnote.marginbackup"), UTType("com.qreader.marginnote.marginpkg")]` (compact-mapped), and set `panel.allowsOtherFileTypes = true`.

- **Sidecar Working Directory Pattern for External Backup Preservations**:
  - **Trap**:
    Overwriting or modifying the original `.marginbackupall` archive or file bundle when users create notes, edit titles, or modify notebooks is inefficient, slow, and risks corrupting original user backups.
  - **Rule**:
    1. **Strictly Immutable Source Backup**:
       Treat the original `.marginbackupall` file or directory as strictly read-only.
    2. **Sidecar Working Folder**:
       Resolve a sidecar directory next to the `.marginbackupall` file named after the backup (or user-defined library alias):
       `backupURL.deletingLastPathComponent().appendingPathComponent(alias.isEmpty ? backupURL.deletingPathExtension().lastPathComponent : alias)`.
    3. **Isolated Working Database**:
       Place `MarginGraph.sqlite` inside the sidecar folder. On first launch, initialize it from the backup or legacy cache. Connect `self.database` directly to `workingDbURL`. If the user updates the library alias in Library Management, automatically rename the sidecar folder on disk to match.

- **MarginNote Package Exporter (`MarginPackageExporter`) CoreData Architecture**:
  - **Trap**:
    Attempting to construct a MarginNote `.marginpkg` from scratch by writing ad-hoc tables fails because MarginNote requires strict CoreData metadata (`Z_METADATA`, `Z_PRIMARYKEY`, `Z_MODELCACHE`, NSStoreUUID, entities `ZBOOKCONFIG`, `ZTOPIC`, `ZBOOKNOTE`, `ZMEDIA`). Furthermore, zip archives without Mac OS X extended attributes (`__MACOSX`) or zipped with standard tools can fail MarginNote checksum checks.
  - **Rule**:
    1. **Embedded Template SQLite Database**:
       Embed a clean, minimal, gzipped `.marginnotes` CoreData SQLite template in code. At export time, decompress to a temporary folder, and populate using standard SQLite queries.
    2. **Coordinate & Page Number Mapping**:
       MarginNote page numbers in `ZSTARTPAGE` and `ZENDPAGE` are 1-based (add 1 to 0-based page indexes). Encode `highlightRects` into binary property lists (`ZHIGHLIGHTS`) matching MarginNote's `{{x, y}, {w, h}}` string array schema.
    3. **Ditto Archiving**:
       Archive `.marginpkg` using `ditto -c -k --sequesterRsrc <stagingDir> <targetPkgURL.path>` to produce valid, MarginNote-compatible PKZip archives with resource fork safety.

- **AppModel Single Source of Truth for Menu Bar Commands and Modal Sheets**:
  - **Trap**:
    In SwiftUI on macOS, declaring modal presentation state as `@State` inside the `App` struct (`@State private var isShowingManageLibraries = false`) creates a disconnected state slice. Menu bar commands in `CommandGroup` modifying that `@State` or views calling closures can fail to trigger SwiftUI scene updates or dismiss sheets unpredictably.
  - **Rule**:
    Always place sheet and modal presentation states on the `@MainActor` `AppModel` (`@Published var isShowingManageLibraries = false`). Bind sheets using `.sheet(isPresented: $model.isShowingManageLibraries)` and invoke from menus or views with `model.isShowingManageLibraries = true`.

- **SQLite WAL Mode Incompatibility on SMB / NFS Network Volumes**:
  - **Trap**:
    SQLite's Write-Ahead Logging (WAL) mode requires POSIX shared memory / `mmap` for the shared memory index file (`<db>-shm`). Network filesystems such as SMB, NFS, and AFP do not support shared memory mapping or POSIX file locks suitable for WAL indexing. Opening or querying a WAL-mode SQLite database located on an SMB network share fails immediately with `SQLITE_CANTOPEN` (14) (`"unable to open database file"`), preventing external backup databases (e.g. sidecar databases on NAS storage) from loading. Furthermore, if a database file was created locally in WAL mode and then copied to an SMB share, its page 1 header bytes 18 & 19 retain version `2` (WAL mode), which causes SQLite to fail on open before executing any user `PRAGMA`.
  - **Rule**:
    1. **Network Volume Detection**:
       Check whether database URLs reside on remote filesystems using `URLResourceValues.volumeIsLocalKey` (traversing up parent directories if the target path does not yet exist).
    2. **Rollback Journal Mode for Network Volumes**:
       When opening databases on remote/network filesystems, strictly enforce `PRAGMA journal_mode = DELETE;` (or `TRUNCATE`). Only use `PRAGMA journal_mode = WAL;` on local volumes (`volumeIsLocal == true`).
    3. **Page 1 Header Sanitization & Local Temp Checkpointing**:
       Before opening an existing database on a network volume, inspect the first 100 bytes of the file. If bytes 18 or 19 equal `2` (indicating WAL format), copy the database and its `-wal` / `-shm` sidecars to a local temporary directory on APFS, open it locally, execute `PRAGMA wal_checkpoint(TRUNCATE);` followed by `PRAGMA journal_mode = DELETE;`, close it, and replace the network file with the sanitized rollback-journal database.
- **Package Container Boundary Invariant vs Relative Path Prefix Delimiter Trap in `repairDocumentFolders`**:
  - **Trap**:
    When repairing document folder assignments by matching physical subdirectories against the library path, using `parentDir.hasPrefix(libPath)` without ensuring a path delimiter (`/`) causes false matches when companion sidecar folders share names with `.marginbackupall` bundles (e.g. `parentDir` = `/path/MarginNoteBackup.marginbackupall` matched `libPath` = `/path/MarginNoteBackup`). Stripping the prefix produced `.marginbackupall`, which created a bogus folder named `.marginbackupall` and trapped root documents inside it. Furthermore, `.marginbackupall` and `.marginpkg` files are bundle archives/packages, never user folders.
  - **Rule**:
    1. **Strict Path Delimiter Boundary**: Always enforce path component boundaries (e.g. ensuring `parentDir == libPath || parentDir.hasPrefix(libPath.hasSuffix("/") ? libPath : libPath + "/")`) before computing relative paths.
    2. **Package Container Invariant**: Any path component matching `*.marginbackupall` or `*.marginpkg` is a package archive container, NEVER a user folder. Any document directory directly inside that component represents the library root (`folder_id = nil`).
    3. **Automated Folder Repair**: In `repairDocumentFolders()`, detect and eliminate bogus folders named `.marginbackupall` or ending in `.marginbackupall` / `.marginpkg`, reset their documents to `folder_id = nil`, and merge child folders into existing root folders.

- **LibraryManager Companion Consolidation & Dual-Mode Default Switching**:
  - **Trap**:
    Users can open or register either the `.marginbackupall` package or the extracted sidecar working directory in `LibraryManager`. Both point to the same library and sidecar SQLite database. Registering both created duplicate entries, conflicted user-set `isDefault` flags, and caused "Switch to Default Library" to revert to built-in storage instead of the user's chosen default library.
  - **Rule**:
    1. **Companion Entry Consolidation**: In `LibraryManager`, consolidate companion entries (`.marginbackupall` bundles and matching sidecar directories) into a single unified record, preserving user aliases, working folder paths, and `isDefault` flags.
    2. **Dual-Mode Default Library Switching**: `AppModel.init()` and `switchToDefaultDatabase()` must check `LibraryManager.shared.defaultLibrary`. If the default library is external, open `defaultLib.path`; if built-in, open Application Support. The top banner must dynamically show a blue `DEFAULT` badge and `Switch to Built-in Library` when the active external library is the default.
    3. **Explicit Action Labels & Universal Shelf Access**: Always provide a prominent `[Manage Libraries…]` button in the document shelf header bar across all libraries. In modal management cards, avoid ambiguous icon-only buttons; use explicit text buttons (`[Rename Library]`) with inline editing fields.

- **PDF Highlight Extraction & Consecutive Note Clustering Importer (`PDFHighlightImporter`)**:
  - **Trap**:
    When PDFs highlighted by external viewers (e.g. Preview, Acrobat, GoodNotes, Skim, MarginNote) are imported into MarginGraph:
    1. Highlights are often split into multiple sub-annotations or line-by-line fragments even when they belong to the same sentence or paragraph.
    2. Blindly treating every PDF highlight annotation as an isolated card floods study notebooks with hundreds or thousands of fragmented single-line notes (e.g. 892 raw annotations in *Homo Deus* collapsing down to 251 coherent note cards).
    3. Treating general punctuation (like periods, exclamation marks, semicolons) as ignorable between highlights causes separate sentences and distinct thoughts to be incorrectly merged into one card.
    4. Using LaunchServices `open -a <executable>` to test raw command-line debug binaries fails with OS status -10811 because the executable in `.build/` is a raw binary, not an `.app` bundle.
  - **Rule**:
    1. **Two-Stage Sequential User Decision Dialogs (`NSAlert`)**:
       - Alert 1: Check if PDF contains highlights (`PDFHighlightImporter.hasHighlights(in:)`). If found, ask user whether to convert highlights into notebook cards (`[Turn into Cards]`, `[Skip]`).
       - Alert 2: If yes, ask user whether to merge consecutive notes (`[Merge Consecutive Notes]`, `[Keep Separate Cards]`, `[Cancel]`).
       - Run both synchronously on `@MainActor` in sequence before performing database operations.
    2. **Strict Consecutive Note Adjacency Criteria**:
       - Two highlights $H_1, H_2$ are consecutive if and only if:
         a) They are adjacent in document reading order (same page and $H_2$ follows $H_1$ vertically/horizontally, OR consecutive pages where $H_1$ is at the bottom of page $N$ and $H_2$ is at the top of page $N+1$).
         b) They have the exact same color / palette index (`colorIndex(for:)`).
         c) The text between them in the document text stream contains strictly zero non-whitespace characters except word-break hyphens (`CharacterSet.whitespacesAndNewlines.union(CharacterSet(charactersIn: "-‐‑‒–—"))`). Never ignore standard punctuation or sentence boundaries.
    3. **Non-Destructive PDF Handling**:
       - Keep the original PDF file completely intact and untouched. Highlights are imported purely as `NoteCard` records attached to a dedicated study topic with accurate PDF page references and bounding boxes.
     4. **On-Demand Access & Boundary Clamping**:
       - Expose "Import PDF Highlights…" in the shelf document card menu (`DocumentActionCardView`), shelf right-click context menu, and the reader top toolbar `...` popover menu (`DocumentOptionsMenuView`), strictly clamped within window bounds via `InWindowPopoverContainer`.
    5. **CLI Launch Argument Support for Headless/Agent Testing**:
       - Support `--import-document <path>` in CLI arguments so agents can launch and test document import workflows directly from `.build/arm64-apple-macosx/debug/MarginGraphApp` without relying on `open -a` or system file dialog interaction.

- **PDF Highlight Perceptual Color Matching & Collision-Free Hungarian Bipartite Assignment**:
  - **Trap**:
    1. **Euclidean RGB Distance vs Perceptual Hue Trap**:
       Comparing PDF highlighter colors to app palette colors in standard Euclidean RGB space (`sqrt(dr^2 + dg^2 + db^2)`) produces severe misclassifications. For example, standard bright yellow highlighter pens (`#fff7c7`, RGB `1.0, 0.969, 0.779`) compared to MarginGraph pastel yellow (`#f3eca0`, index 0, RGB `0.953, 0.925, 0.627`) have a large blue difference ($\Delta b = 0.152$). In Euclidean RGB space, this yellow highlight is falsely closer to Peach (`#fed7aa`, index 12, $\Delta b = 0.034$), causing yellow highlights in PDFs to turn into peach cards. Human vision distinguishes highlight markers almost entirely by hue angle ($\sim 52^\circ$ for yellow vs $55^\circ$ for MarginGraph yellow vs $21^\circ$ for peach).
    2. **Nearest-Neighbor Color Collisions**:
       Mapping each PDF highlight independently to its nearest palette color causes distinct colors used in the same document (e.g. Lime Green vs Pure Green, or Sky Blue vs Teal) to collapse into the exact same MarginGraph palette slot (e.g. Green index 1). This destroys the reader's visual hierarchy and causes `areConsecutive` to erroneously merge distinct-color highlights into single cards.
  - **Rule**:
    1. **HSV Circular Perceptual Distance**:
       Convert colors to HSV and compute circular hue difference: `min(|h1 - h2|, 360 - |h1 - h2|)`. Weight hue heavily over saturation and value: `distance = (hueDiff^2 * 5.0) + (satDiff^2 * 0.5) + (valDiff^2 * 0.5)`. Apply gray penalties when mapping chromatic highlights to low-saturation grays.
    2. **Document-Level Hungarian Bipartite Matching (Collision-Free)**:
       Before importing highlights from a document, cluster all unique highlight pen colors in the PDF (Euclidean distance threshold $\le 0.035$). If $N$ clusters exist ($N \le 16$), assign each cluster to a unique MarginGraph palette index using the Hungarian algorithm (minimum-weight bipartite matching on the $N \times 16$ cost matrix). This ensures globally minimal perceptual distortion while strictly guaranteeing zero color collisions across the document.
    3. **Double-Guarded Consecutive Note Merging**:
       In `areConsecutive(h1:h2:in:)`, require both `h1.colorIndex == h2.colorIndex` AND raw PDF color consistency (`isSamePDFColor(h1.color, h2.color, threshold: 0.04)`), preventing disparate pens from merging even if mapped close together.

- **Intra-Line PDFKit Spurious Newline Cleanup & Punctuation Attachment (`cleanPhysicalLineText`)**:
  - **Trap**:
    Apple PDFKit's `page.selection(for: lineBox)?.string` injects spurious newline characters (`\n`) between adjacent text runs, font styling shifts, or `Tj` operator chunks even within a single physical line (e.g. `across its mind.\n‘There was something...`, `mushroom clouds. Oh well, it was just a bad dream.\n’ Going to the bathroom,`, `‘God’s will be done’\n. Rather,`). Blindly extracting or joining selections orphans punctuation and quote marks onto separate lines and corrupts card excerpts.
  - **Rule**:
    Process physical line text with `cleanPhysicalLineText(from:)`:
    1. Split line text by newlines and trim whitespace.
    2. Join chunks using character attachment rules: attach closing quotes (`’`, `'`, `”`, `"`) and punctuation (`,`, `.`, `;`, `:`, `!`, `?`, `)`) to the preceding word without spaces.
    3. Separate regular words and opening quotes with a single space.
    Extracted physical lines are guaranteed to be clean, single-line strings without internal spurious breaks.

- **Strict Sentence & Paragraph Boundary Detection in Consecutive Highlight Merging**:
  - **Trap**:
    Using naive `.hasSuffix(".")` to detect completed sentences fails when an excerpt ends with sentence-ending punctuation followed by closing quotes, parentheses, brackets, or footnote citations (e.g. `die from them.)` or `bad dream.’`). The failed suffix check allows distinct paragraphs (such as an indented opening sentence of the next paragraph) to merge across paragraph or page boundaries ($N \to N+1$).
  - **Rule**:
    1. **Punctuation Trimming Before Suffix Checking**:
       Strip trailing closing characters (`"”\"'’)]}）】」』”’"`) before checking whether an excerpt ends with sentence-ending punctuation (`endsWithPunct`: `.`, `!`, `?`, `;`, `:`).
    2. **Paragraph Boundary Guards**:
       If an excerpt ends with sentence-ending punctuation, check whether it terminates a paragraph using layout geometry:
       - `isShortLine`: line width is shorter than standard column width (ragged right margin).
       - `isNextIndented`: the next highlight line starts significantly to the right (paragraph indentation).
       If either condition holds, treat the boundary as a distinct paragraph and do NOT merge consecutive highlights.
    3. **Cross-Page Paragraph Preservation**:
       In cross-page merging ($N \to N+1$), completed paragraphs at the bottom of page $N$ (`endsWithPunct && (isShortLine || isNextIndented)`) must never merge into new paragraphs at the top of page $N+1$.

- **Startup $O(N^2)$ Deduplication Avoidance & Asynchronous Background Document Sync**:
  - **Trap**:
    Running disk scans and document synchronization (`syncAvailableDocuments()`) synchronously on the Main Thread in `AppModel.init()` blocks window rendering. Furthermore, calling SQLite queries (like `allTopics()`) inside nested loops over hundreds of documents or performing quadratic string comparisons across thousands of dummy topics causes multi-second UI freezing on app startup.
  - **Rule**:
    1. **$O(1)$ In-Memory Lookups**:
       Pre-fetch and cache topics and documents into `[String: Set<String>]` and `[String: String]` Dictionaries/Sets before running maintenance passes, reducing query complexity from $O(N^2)$ to $O(1)$.
    2. **Detached Asynchronous Startup Task**:
       Move `database.syncAvailableDocuments()` out of the synchronous `AppModel.init()` flow into a detached background task (`Task.detached(priority: .utility)`), dispatching any subsequent UI state reload back to `@MainActor`. Startup completes in milliseconds.

- **Bookshelf Thumbnail Generation Must NEVER Trigger Heavy Document Conversions (`existingConvertedPDFURL`)**:
  - **Trap**:
    In `DocumentCoverView.generateCoverThumbnail`, falling back to `try? EBookConverter.ensureConvertedPDF(for: url).pdfURL` when an EPUB or ebook lacked an extracted cover image triggered full document conversion (spawning Calibre's `ebook-convert` or WebKit rendering). When documents are located on remote network shares (SMB/NFS) or when multiple ebooks appear on the bookshelf, every item without a cover spawned external processes in parallel, pegs CPU at 100%, saturates network bandwidth, and causes the entire application to lag and freeze.
  - **Rule**:
    1. **Strictly Non-Converting Thumbnail Resolution**:
       Shelf thumbnail generation passes must NEVER run document format conversions. Use `EBookConverter.existingConvertedPDFURL(for: url)` which strictly inspects whether a converted PDF already exists on local disk.
    2. **Network Volume Guard**:
       On network shares without sidecar `.md5` files, avoid reading megabytes over SMB just to compute hashes for thumbnail checks; return `nil` immediately.
    3. **Graceful Card Cover Fallback**:
       When no thumbnail is cached or available, display the native document cover card featuring the document title, format badge (`EPUB`, `MOBI`, `AZW3`, `DOCX`, etc.), and icon. Format conversions are deferred strictly until the user actively opens the document to read it.

- **Topic Hijacking by Eager Topic Selection & Default `attachToTopic: true`**:
  - **Trap**:
    `reloadLibrary()` eagerly defaulted `selectedTopicID = topics.first?.id` even during normal bookshelf browsing. If topics were sorted alphabetically, any topic starting with a whitespace (e.g. `" Balkrishna M Sadekar..."`) became `topics.first`. When opening documents or manually triggering highlight imports with `attachToTopic: true` (the previous default), all cards and the document's MD5 were added into `selectedTopicID`, renaming or misattributing unrelated topics.
  - **Rule**:
    1. **Guard Eager Selection**: Only set `selectedTopicID = topics.first?.id` when `isInStudyWorkspace` is actively true, preventing bookshelf browsing from pinning background topic state.
    2. **Default `attachToTopic: false`**: Default `attachToTopic` to `false` when opening or picker-importing documents unless explicitly requested from inside an active study set.
    3. **Topic Matching & Auto-Repair**: In `handlePDFHighlightImport` and `openDocumentInReader`, match existing topics by MD5 or title before creating new topics, and auto-repair/rename single-book topics (`bookMD5List.count == 1`) whose titles mismatch `cleanDocTitle`.
    4. **Cascade Document Deletion**: When deleting a document, clean up `doc.md5` from all topics' `bookMD5List` and delete empty orphaned topics with 0 books and 0 cards.

- **Consecutive Highlight Merging with Footnote Links and Early Line Breaks (`isIgnorableBetweenText`)**:
  - **Trap**:
    Naive text checks between highlights rejected merging when highlights spanned across footnote link citations (e.g. `germs.[20] Scientists` or `cells.[21] Microorganisms`) or lines with early line breaks (ragged right margin with trailing whitespace/newlines). This broke large continuous highlights into fragments whenever a footnote number or line break occurred.
  - **Rule**:
    1. **`isIgnorableBetweenText(text:rect:on:)`**:
       Ignore whitespace, em/en-dashes, regex-matched footnote citations (`\d+`, bracketed numbers, footnote symbols `*`, `†`), and PDF link annotations covering the gap (`annot.type == "Link"`).
    2. **Line Break & Indent Geometry**:
       For multi-line highlights, check the rest of the previous line, the vertical gap, and the indentation of the next line using `isIgnorableBetweenText`.
    3. **Paragraph Preservation with `\n\n`**:
       When merging consecutive highlights across true paragraph boundaries, join the text using `\n\n` so paragraph breaks remain cleanly formatted inside the resulting note card.

- **Multi-Display macOS UI Automation & Negative Coordinate Traps**:
  - **Trap**:
    Secondary displays (e.g. AirPlay displays or extended monitors positioned to the left of the main screen) have negative coordinate origins (e.g. `X: -1711, Y: 50`). CLI tools like `cliclick` fail to parse negative coordinates, misinterpreting them as CLI flags or screen 0 coordinates, accidentally clicking Display 0 and disrupting user workflows.
  - **Rule**:
    Use AppKit's Accessibility API (`AXUIElementCreateApplication`, `AXUIElementPerformAction(..., kAXPressAction)`) to programmatically trigger buttons and UI actions without mouse click simulation or coordinate translation. When window movement is necessary, set `kAXPositionAttribute` directly via `AXValueCreate(.cgPoint, &pt)`. Always use `screencapture -D <displayIndex>` with the specific display index to inspect and verify secondary screens.

- **SwiftUI vs AppKit Font Metrics Mismatch in MindMap Card Height (`minimumLineHeight`)**:
  - **Trap**:
    SwiftUI `.font(.system(size: 11.5))` + `.lineSpacing(2)` spaces lines using `ceil(font.ascender - font.descender)` (14.0pt + 2.0pt = 16.0pt/line). AppKit's `NSAttributedString.boundingRect(with:options:)` without `minimumLineHeight` ignores font ascent/descent rounding and steps lines at ~15.0pt/line. On long multi-paragraph cards (e.g. 100+ lines in merged cards), this 1.0pt deficit per line accumulates to a 100+ point deficit. Because `TreeLayout` positions cards using `measureTextHeight`, underestimating card height causes consecutive cards to vertically collide and overlap in mindmap view.
  - **Rule**:
    1. **Enforce Minimum Line Height**: In `TreeLayout.measureTextHeight`, always configure `NSMutableParagraphStyle` with `let fontLineHeight = ceil(font.ascender - font.descender); if fontLineHeight > 0 { paragraphStyle.minimumLineHeight = fontLineHeight }`.
    2. **Safety Buffer**: Add a safety buffer (+8pt) to `estimatedCardHeight` to absorb subpixel antialiasing and padding variances.
    3. **Top Frame Alignment**: In `MindMapCanvasView`, specify `alignment: .top` for card `.frame(width: w, height: h, alignment: .top)` so card headers stay firmly pinned to the top of layout frames.

- **One Native Note vs Multi-Segment Cards in PDF Highlight Merging**:
  - **Trap**:
    When consecutive highlights are merged into a card, storing them as multiple `excerptSegments` causes `PDFReaderView` to render each segment with individual brackets, separate selection handles, and multi-highlight interaction states. Users expecting a unified native highlight note instead see multiple fragmented highlights joined together.
  - **Rule**:
    1. **User Choice via Sequential Alerts**: After the user selects "Merge Consecutive Notes", present a follow-up alert asking whether to merge into "One Native Note" (`singleNativeHighlight: true`) or "Several Highlighted Areas" (`singleNativeHighlight: false`).
    2. **Contiguous Rect Unification**: For `singleNativeHighlight == true`, merge overlapping or contiguous line rects across lines and pages into unified line rects via `PDFHighlightResolver.mergeContiguousLineRects(allRects)` and set `excerptSegments = []`.
    3. **Single Native Note Semantics**: When `excerptSegments` is empty, `card.effectiveSegments` produces a single unified `ExcerptSegment(id: id, text: highlightText, rects: highlightRects)`. In `PDFReaderView`, the entire merged text acts as a single continuous native highlight note with one set of handles and brackets.

- **Replacing Original PDF Highlight Annotations with App Native Highlights & Sidecar MD5 Invariant**:
  - **Trap**:
    When PDF highlights are turned into notebook cards, if the original PDF annotations (`Highlight`, `Underline`, `StrikeOut`) remain embedded in the PDF document, deleting a card or excerpt segment in MarginGraph removes the app's dynamic highlight but leaves the original PDF annotation permanently visible on the page.
    Furthermore, if original annotations are stripped and the PDF is saved to disk via `PDFDocument.write(to:)`, the file's raw byte SHA-256/MD5 changes. If `PDFDocumentManager` recomputes the MD5 from raw bytes upon the next application launch, all database linkages (`documents`, `topics`, `cards` matching `bookMD5`) break, orphaning all notes.
  - **Rule**:
    1. **Strict Distinction Between App & Original Annotations**: `PDFReaderView` paints dynamic card highlights with `contents = "MarginGraph-card-highlight"` or `"MarginGraph-card-emphasis"`. When detecting, counting, extracting, or deleting original PDF annotations, always filter out annotations where `annot.contents?.hasPrefix("MarginGraph-") == true`.
    2. **Strip Original Annotations on Import & Document Load**: When turning highlights into cards (or opening an existing document with cards), call `PDFHighlightImporter.deleteOriginalHighlights(from:extracted:docModel:)` to remove original highlight/underline/strikeout annotations from all pages in-memory and persist the cleaned PDF.
    3. **Guarantee Sidecar `.md5` Before Rewriting PDF**: Whenever saving a modified PDF to disk, ALWAYS compute/retrieve the authoritative document MD5 and write it to `<fileURL.path>.md5` (and `<fileURL.path>.pdf.md5`) *before* executing `document.write(to: targetURL)`. This permanently anchors document MD5 immutability and protects database integrity.
    4. **Failsafe Overlap Cleanup on Delete**: In `delete(cardID:)` and `deleteSegment(cardID:segmentID:)`, scan the `PDFDocument` for any lingering non-MarginGraph annotations intersecting the deleted card/segment's line rects, remove them from the page, ensure the sidecar `.md5` exists, and write the document to disk.

- **Document Switching Performance & Zero Synchronous Network Disk Writes**:
  - **Trap**:
    In `switchToDocument()`, calling synchronous disk operations like `PDFHighlightImporter.deleteOriginalHighlights(from:extracted:docModel:)` whenever a document was selected forced a full page-by-page annotation scan and synchronous `PDFDocument.write(to: targetURL)` on the main thread. When documents were hosted on external volumes or SMB network shares (e.g. `/Volumes/omv/backups/marginnote/main/...`), this stalled the main thread for 20-30 seconds on every document click.
  - **Rule**:
    1. **Zero Synchronous PDF Disk Writes on Document Open**: `switchToDocument()` must be instantaneous (< 500ms). Never invoke `PDFDocument.write` synchronously during document switching or reader loading. Stripping original annotations should be done asynchronously or specifically during highlight import operations.

- **Unconditional Synthetic Document Root Card Filtering Across All Libraries & TreeLayout Clamping**:
  - **Trap**:
    MarginNote creates a synthetic document root card for each imported book (e.g. "Ahrens_2017_How-to-take-smart-notes") with radiating links to hundreds of child notes. When `filterMarginNoteDocumentRootCard` was gated behind `if isExternalDatabase`, it was skipped when `isExternalDatabase` was false (such as during initialization or in the built-in library), displaying the synthetic card and 47+ radiating link lines. In multi-book topics, reachability across the entire topic was under 80%, causing the root card not to be recognized. Furthermore, in `TreeLayout`, arbitrary coordinate clamping (`explicitFirstY < 5000`) caused large topics where $Y \ge 5000$ (Ahrens spans $Y$ up to $67,600$) to reset their positions and overlap.
  - **Rule**:
    1. **Unconditional Root Filtering**: Filter synthetic document root cards unconditionally in all libraries (built-in and external) and whenever reloading study sets or document cards.
    2. **Multi-Book Topic Support**: Compute reachability per book (`bookCards`) as well as across the whole topic, iteratively stripping all synthetic root cards, promoting their children to roots (`groupNoteId = nil`), and purging root card IDs from `mindLinks` and `topicLinks`.
    3. **Remove Arbitrary Coordinate Clamping**: In `TreeLayout`, support arbitrarily large coordinate spaces ($Y > 20$, `.isFinite`) without artificial upper bounds.

- **Mandatory Pre-Commit Benchmark & Non-Overlapping Layout Verification**:
  - **Trap**:
    Performance regressions (e.g. network disk stalls on document open) and layout regressions (card overlaps or root card radiating lines) can silently creep into code changes if not verified before commit.
  - **Rule**:
    Two automated tests in `Tests/MarginGraphCoreTests/MindMapTests.swift` are mandatory before any commit:
    1. `testMandatoryBenchmarkDocumentOpenAndCardClickSpeed`: Verifies document opening (< 500ms) and card click responsiveness (< 100ms) with both mock data and real PDF documents.
    2. `testMandatoryMindMapLayoutZeroOverlapsAndRootIgnored`: Verifies that synthetic document root cards are pruned and that every pair of visible card bounding boxes in mindmap layout has zero intersections (0 overlaps) across both synthetic forest benchmarks and real library topics.
    No commit is permitted unless both tests pass cleanly.

- **Sparse Outlier Coordinates & Cohesive Column Layout in Imported MindMaps**:
  - **Trap**:
    In imported MarginNote databases, a document might have hundreds of cards with unassigned coordinates (`mind_x = nil`) and only a tiny handful of outlier cards with manual coordinates (e.g. 11 cards out of 678 cards with $X \in [702, 17678]$ and $Y \in [-96977, 122886]$). If `TreeLayout` clusters columns based on any existing finite $X$, it creates 10 single-card columns spanning 18,000 pixels, inherits extreme vertical offsets, and packs the remaining 667 cards past $X = 18000$.
  - **Rule**:
    1. **Cohesiveness Threshold for Explicit Columns**: Only cluster explicit columns when a significant portion of root cards have explicit coordinates (`rootsWithExplicitX.count == roots.count || ratio >= 0.35`). When explicit roots are sparse (< 35%), treat all roots as unpositioned and pack them into uniform vertical columns of `maxColumnHeight` (e.g. 900pt).
    2. **Reading Order Sorting**: In `TreeLayout.cardOrder`, prioritize document page order (`card.startPage`) when available, falling back to coordinate $Y$ and creation time.

- **Robust Synthetic Document Root Detection Without Arbitrary Reachability Thresholds**:
  - **Trap**:
    MarginNote synthetic document root cards (empty text cards created to anchor book title notes) do not always link to 80% of cards (in large books, a user may only link 47 out of 678 cards, resulting in < 7% reachability). An 80% reachability requirement fails to filter the root card, leaving the book title card with dozens of radiating cross-links.
  - **Rule**:
    Detect synthetic root cards using robust structural signatures: empty highlight & notes text, nil `startPage`, nil `groupNoteId`, no incoming parent/links, and either coordinate `(10000, 10000)` or high outbound links ($\ge 10$ links, or $\ge 5$ links reaching $\ge 5\%$ of same-book cards).

- **MarginNote Imports Use Structural Branches**:
  - **Trap**: MarginNote stores children in `ZMINDLINKS` even when the child has no `ZGROUPNOTEID`. Storing those pairs as reference links produces dashed lines and leaves the children outside the parent's foldable branch.
  - **Rule**: After pruning synthetic roots, write unambiguous, acyclic same-notebook relationships into `groupNoteId`. Preserve explicit parents, child-map membership, and independent references. Upgrade legacy copies only for the notebook being opened or merged, using the matching source ID and old unlabeled one-way link to identify each duplicated encoding. Normalize retained package snapshots before comparing them so the repair alone preserves exact round-trip export.

- **MarginNote Merged Selections Share One Card**:
  - **Trap**: A `ZGROUPNOTEID` fragment referenced by an owning note's archived `ZNOTES` `LinkNote` entry is part of that note. Loading the fragment as a branch duplicates text and makes the second PDF selection behave like a separate note.
  - **Rule**: Confirm both native fields, retain the owner's ID, and store each selection with its own ID and rectangles. Avoid duplicating excerpt text already present in the owner's note body. Keep fragment links resolvable to the owner. For imports made before `ZNOTES` was decoded, repair only matching unpositioned fragments whose full excerpt is mirrored in the owner. Repair the open notebook transactionally and record completion. Move deck and review state before removing a duplicate row, and update the surviving SQLite row in place to preserve its deck membership.

- **Preserve Imported Rich Comment Tables**:
  - **Trap**: `ZNOTES_TEXT` flattens a MarginNote checklist into loose lines. The `HtmlNote` entry in `ZNOTES` provides the original RTF, including its table cells and headings.
  - **Rule**: Retain the RTF alongside the searchable plain text. Recover it from the scoped native notes database in a retained package once per document, matching present-day comment text before applying it. Use TextKit table layout for both card measurement and rendering.

- **Read Native MarginNote Tag Assignments**:
  - **Trap**: A package can leave `ZBOOKTAG` empty and include its hashtag catalog in `ZTOPIC.ZHASHTAGS`. The selected tag can be a standalone archived `TextNote` in `ZNOTES`, while the flattened comment appears to contain ordinary text.
  - **Rule**: Match complete archived tag entries against their notebook's declared catalog. Store the assignment as a tag and append its searchable hashtag to the comment. Move original standalone entries to the end when the match is unambiguous. Restore missing comments once for older retained imports, honoring tags the reader has removed.

- **Keep Empty Canvas Notes as Drafts**:
  - **Trap**: Inserting a free canvas note before editing creates an empty local card when the user cancels.
  - **Rule**: Open a free note as an unsaved draft and insert it only after the user saves nonblank content.

- **Defensive Canvas Viewport Validation Against Empty Canvas Coordinates**:
  - **Trap**:
    The SQLite `documents` table may store stale or out-of-bounds pan/zoom coordinates (e.g. `mind_pan_x: -1126.42, mind_pan_y: -873.58`) pointing to empty canvas space. Restoring these coordinates on document open displays an entirely blank canvas, requiring the user to manually zoom to fit.
  - **Rule**:
    In `MindMapCanvasView.applyInitialViewport`, validate that the restored viewport actually intersects at least one rendered card frame. If no card intersects the restored viewport, automatically trigger `viewport.zoomToFit(nodes: Array(frames.values))` so content is always immediately centered and visible.

- **Mandatory App Binary Rebuild (`swift build`) Verification**:
  - **Trap**:
    Running `swift test` only compiles test products; it does NOT update `.build/arm64-apple-macosx/debug/MarginGraphApp`. If the user or agent launches `MarginGraphApp` without running `swift build`, the app runs outdated code from a previous build and symptoms appear unfixed.
  - **Rule**:
    Always execute `swift build` (or `swift build --product MarginGraphApp`) after code changes before launching the application binary or declaring completion.



- **MindMap Card Transform and Layout Cache Ownership**:
  - **Trap**: Card `.position(...)` creates a parent-sized layout container around gestures. Mixing center-anchored scaling with top-aligned frames also shifts painted card bounds away from the canvas coordinates. Eagerly computing `TreeLayout.layout` in a `State(initialValue:)` argument repeats text measurement whenever SwiftUI reconstructs the view, even when retained state discards that value.
  - **Rule**: Use explicitly sized card frames, `.scaleEffect(..., anchor: .topLeading)`, a top-leading scaled frame, and `.offset` from `viewport.canvasToScreen(frame.origin)`. Pin the canvas stack to its viewport size. Initialize layout state cheaply, then compute it on appearance or card changes. Measure card heights once per layout pass and share them between packing and placement. Image height reservations must match the rendered thumbnail maximum (120 points). Verify long text sizing with actual `NSHostingView` measurements as well as frame intersection tests.

- **Native Computer Use Requires a Discoverable App Bundle**:
  - **Trap**: The native computer-use app resolver rejected the standalone SwiftPM `MarginGraphApp` executable by both name and path; it was absent from the app inventory.
  - **Rule**: Run `bash scripts/prepare-ui-test-app.sh` to build and wrap the executable in `.build/UITesting/MarginGraph.app` with a bundle identifier and `CFBundleExecutable`. Select the resulting absolute `.app` path through `cua.getApp`, then verify accessibility state and screenshots. Rebuild the wrapper after source changes; do not rely on a stale copied binary. This setup was verified by opening a shelf document and opening/dismissing the reader menu through computer use.

- **External Library Open Must Be Profiled Through the Full UI Path**:
  - **Trap**: Ahrens in the built-in library opened without the external library's long freeze. The UI-test bundle has separate preferences from the bare executable and initially selected a different library. Testing the existing `main/MarginGraph.sqlite` on the network volume reproduced an accessibility timeout around 18 seconds, with recovery observed by 27.5 seconds. A CPU sample showed the main thread blocked in `openDocumentInReader → switchToDocument → reloadLibrary → dueCardCountsByTopic → sqlite3_step → pread`, plus duplicate document-card reads through `switchToDocument` and `reloadStudySet`.
  - **Rule**: Verify the active database and document path before performance comparisons. Avoid full-library aggregate/review refreshes and duplicate card fetches on the document-open critical path, especially on network SQLite. The current mandatory open benchmark covers PDF construction and one card query, not AppModel opening, library refresh, or SwiftUI rendering; passing it does not establish live UI responsiveness. Distinguish computer-use observation overhead from app timing and profile the complete user interaction before claiming a performance fix.

- **Document Recency Updates Must Not Reload Whole Libraries**:
  - **Trap**: `openDocumentInReader` and `switchToDocument` refreshed the entire library for recency-only changes, repeatedly computing review aggregates on network SQLite. `reloadDocumentCards` also re-read all matching cards even though the active notebook already owned its cards. Prefix OR predicates applied directly to card rows forced full table scans of large card bodies.
  - **Rule**: Update document/topic recency in one transaction and mirror those fields in the loaded model arrays. Reuse loaded topic counts for notebook matching and topic cards for notebook document rendering. Keep full library refreshes for actual library changes. Resolve compatible hashes with an index-only subquery before fetching matching card rows; retain exact and both prefix directions. Verify with `EXPLAIN QUERY PLAN` and prefix/cross-topic regression tests. In live external `main` testing, the previous 18-second inspection timeout disappeared: first-open observation completed in 2.8 seconds, reopen in 2.6 seconds, and tab switching in 1.5 seconds (all include computer-use overhead, not app-only benchmark durations).

- **Study Notebook Covers Must Load Outside View Rendering**:
  - **Trap**: The external library Study grid repeatedly checked network file existence while matching documents, then synchronously opened PDFs and rendered cover thumbnails in `NotebookCardView.body`. A main-thread sample showed PDF opening and thumbnail generation dominating the freeze; accessibility inspection repeatedly timed out.
  - **Rule**: Match notebooks using loaded document metadata without filesystem probes. Load covers on a serial background queue and cache both successful and unavailable results across notebook views. Publish images on the main queue only when the view still requests that path. Never perform PDF or network filesystem work in SwiftUI `body`. Live external-library testing showed the Study grid appearing in 1.4 seconds including computer-use observation overhead, with responsive scrolling; this is not an app-only benchmark measurement.

- **Document Routing Must Use Book Ownership and Honor Explicit Detachment**:
  - **Trap**: Opening a document combined attachment, card-hash, and fuzzy-title candidates, then selected the largest notebook by total card count. A large Ahrens notebook with a stale Rock attachment won over Rock's own cards. Opening also renamed the chosen notebook and reattached the book; deleting an attachment could be reversed by card/title fallback on the next open.
  - **Rule**: Rank candidates by matching document-card counts before attachment and exact title evidence, with deterministic ties. Never rename a notebook as a side effect of opening a document. Persist explicit topic/document exclusions (schema version 4) and honor them both in routing and document-list fallbacks; explicit attachment clears the exclusion. Remove compatible prefix attachments and stale last-document state when detaching. Regression tests must cover a larger unrelated notebook, stale in-memory candidates, card/title fallback after detachment, and explicit reattachment. Live external main testing verified Rock's PDF and its own notebook content on initial and repeated opening, with Manage showing only Rock.

- **macOS Privacy Approvals Depend on Code Identity**:
  - **Trap**: The SwiftPM UI-test wrapper originally inherited an ad hoc executable signature whose designated requirement was only a cdhash. A stable bundle identifier alone does not preserve privacy approval across executable rebuilds. Separate file locations may legitimately prompt separately.
  - **Rule**: Sign and verify the full bundle using a consistent certificate-backed signing identity; the preparation script accepts MARGINGRAPH_SIGNING_IDENTITY and detects installed Apple development/distribution identities. Clearly report ad hoc fallback and the absence of a local certificate. Never weaken designated requirements to identifier-only matching or edit TCC grants. The unchanged bundle was restarted and its external network library reopened without a prompt. The sandboxed identity inventory initially reported no certificates, but the escalated build found an existing Apple Development identity and successfully verified a certificate-backed bundle requirement; inspect signing in the same keychain access context as the actual build.

- **Other-App Container Consent Is Not Ordinary Folder Permission**:
  - **Trap**: The user observed recurring “data from other apps” prompts even after approving all prompts and after certificate-backed signing. Apple documents container consent that lasts only for an app instance. The app launched a filesystem synchronization of every built-in document, even when the user intended an external library, and cover rendering read files from other apps’ containers. App-only accessibility observations did not reveal the system privacy dialogs; an apparently responsive app tree was not evidence that no prompt appeared.
  - **Rule**: Do not promise stable signing persists other-app container consent. Load catalog metadata on launch without automatic filesystem synchronization (which can also misclassify denied access as missing files and delete catalog entries). Avoid filesystem/cover probes of Library/Containers and Library/Group Containers during shelf and notebook rendering. Preserve explicit opening of those documents, which may legitimately require consent each session. Stable signing still matters for ordinary folder approvals across builds. Verify launch behavior with system-dialog visibility and incorporate user observations.

- **Preserve Covers with Durable Local Preview Storage**:
  - **Trap**: Skipping thumbnail generation for all protected-container paths hid existing book covers, including Ahrens. That was a user-visible regression, not an acceptable permission fix.
  - **Rule**: Shelf and notebook loaders must read locally persisted preview images before checking or opening the source. On a cache miss, generate the cover asynchronously and atomically save a PNG in MarginGraph/CoverThumbnails. Hash source path plus rendering variant to isolate libraries and sizes. A first generation can need macOS consent; later launches must load the preview without a source stat. Keep filesystem synchronization off the startup path. Do not replace functioning covers with permanent placeholders to suppress prompts.
  - **Verified**: After the user approved initial protected-source access, Ahrens's cover appeared and a 24,655-byte shelf PNG was saved. Quit/relaunch preserved the visible cover on the built-in bookshelf. The full 201-test suite passed, including a cache test that loads an image with an unavailable source path. This verifies cover persistence, not permanent permission to open the protected PDF itself.

- **Mind Map Overview Belongs to the Viewport**:
  - **Trap**: The overview defaulted to collapsed and participated in the canvas content stack, whose layout can grow as zoomed cards extend beyond the viewport. Controls aligned within that content can move outside the clipped visible pane.
  - **Rule**: Initialize overview visibility as expanded. Place expanded overview and collapsed reopen button in a bottom-trailing overlay on the explicitly sized viewport, independently of card geometry and zoom. Only the close/reopen buttons change visibility. Live external Rock testing verified initial expanded display, visibility after repeated zoom-in, close to a contained reopen button, and reopening at the zoomed viewport. Both mandatory benchmark/layout tests passed.

- **Direct Working Databases Need Original Attachment Sources**:
  - **Trap**: Opening an external MarginGraph.sqlite directly cleared media fallbacks, although document paths still pointed into a MarginNote backup. Card image hashes were present but their files were only in the original MarginNotes.sqlite.files directory. The Prefrontal Cortex attachment was a 1120×945 PNG named by its hash, not an inline ZMEDIA blob.
  - **Rule**: When opening a working database directly, derive backup package roots from its retained document paths and reconnect their media directories and original SQLite fallback. Keep deterministic root ordering and clear old database handles before changing sources. Live external Rock verification confirmed the brain image renders inside the Prefrontal Cortex card. Both mandatory benchmark/layout checks passed.

- **Imported Child Maps Are Anchor Branches, Not Separate Topics**:
  - **Trap**: MarginNote stores Child Map 0 as an empty map-anchor card in the same topic, with ZMINDLINKS pointing to Your Brain. Prefrontal Cortex is reachable below that root. Imported anchors and links already existed, but the canvas laid all topic cards out together and hard-coded Main MindMap in its header.
  - **Rule**: Detect child-map anchors and partition their reachable branches from the main layer. Project ordered mind links into a cycle-safe display hierarchy while retaining explicit group parents and preserving stored cards. Use the same projected cards for layout and tree connectors. Selecting a card routes to its owning child map; provide a contained layer selector for manual switching. Live external Rock verification displayed Child Map 0, the connected Your Brain hierarchy, and Prefrontal Cortex with its image. Full 202-test suite passed, including ownership/partition/hierarchy/cycle regression and both mandatory checks. This reconstructs hierarchy with MarginGraph's layout rather than promising pixel-identical MarginNote coordinates.

- **Balance Automatic Mind Maps by Measured Content Area**:
  - **Trap**: A column-height heuristic based only on card count produced very different overview proportions for books with short notes versus long excerpts. Translucent overview backgrounds also allowed unrelated canvas text to show through.
  - **Rule**: Size automatic column packing from measured subtree heights and widths with a consistent 3:2 target. Preserve complete branches and explicitly positioned columns; do not stretch individual cards to force every hierarchy to the same shape. Keep the fixed-size overview background opaque. Regression coverage must compare different excerpt lengths and assert both reasonable aspect ratios and zero intersections. Live external Rock and Ahrens testing verified denser, contained overviews and PDF rendering; the reader More menu remained within the window. All 203 tests, including both mandatory pre-commit checks, passed.

- **Sanitize Export Suggestions Before Presenting NSSavePanel**:
  - **Trap**: Package contents sanitized filenames, but document/folder save-panel suggestions interpolated raw titles. macOS displayed a title colon as a slash in the save field.
  - **Rule**: Reuse MarginPackageExporter.sanitizeFilename for both document and folder default export basenames before adding the timestamp and extension. Live verification for Homo Deus showed Homo Deus_ A Brief History of Tomorrow with its timestamp and .marginpkg extension; cancel the dialog to avoid an unnecessary export. All 204 tests passed, including both mandatory checks and slash/colon regression coverage.

- **Package Round Trips Do Not Establish MarginNote Notebook Compatibility**:
  - **Trap**: MarginGraph could reimport its exported notes by topic ID, but the package omitted ZTOPIC.ZMINDLINKS entirely. The native reference package enters its notebook through an anchor note with ordered mind links. Exported BookConfig titles also used display titles rather than packaged PDF basenames, and all exports reused the template's Core Data store UUID.
  - **Rule**: Export a stable notebook root linked from each topic, connect retained hierarchy children, assign missing coordinates, serialize mind positions as comma-separated pairs, and remove references to unexported cards. Scope book lists to included documents and use file basenames in BookConfig. Generate a fresh store UUID and exclude resource-fork ZIP entries. Test native SQL relationships independently of MarginGraph's forgiving importer, as well as round trips. Live Homo Deus export retained 224 original cards plus its root, all 225 positions, no dangling links, and passed SQLite integrity checking; document/PDF/map and contained reader menu were also exercised. All 204 tests and both mandatory checks passed. The user's macOS MarginNote license is read-only, so native notebook import was not verified; structural comparison must not be reported as successful MarginNote import.

- **Native Highlight Archive Types and EPUB Source Preservation**:
  - **Trap**: The user reported a MarginNote import crash after the notebook-root fix. Comparing the reference package's binary plists revealed that ZHIGHLIGHTS is an NSKeyedArchiver NSMutableArray of NSMutableDictionary records, with gzip-compressed JSON textSelData containing typed CGRect objects. Our exporter wrote a dictionary root with textSelLst; the forgiving MarginGraph importer accepted this incompatible shape. Synthetic roots also incorrectly received page 1 and brace-wrapped start/end coordinates differed from the reference. Converted EPUBs were packaged from their hash-named cached PDFs.
  - **Rule**: Match the native highlight archive container types and gzip textSelData representation; validate decoded archive roots independently of our importer. Keep absent pages SQL NULL and serialize positions as comma-separated pairs. For converted EPUBs, resolve the original source_path and package the actual EPUB under a sanitized display-title filename. Fail explicitly when the original source is missing, and propagate copy errors. Do not attach cached-PDF page rectangles to an original EPUB: retain notebook text while omitting those invalid navigation anchors. Use matching readable basenames in BookConfig.
  - **Verified**: Fresh live exports contained all 224 Homo Deus highlights in native array/gzip form and the Short Stories source EPUB byte-for-byte under its proper name, without a cached PDF. Both databases passed integrity checking. The app's PDF, mind map, and contained reader menu were exercised. All 205 tests and both mandatory pre-commit checks passed. Native iOS import/crash resolution remains unverified because macOS MarginNote is read-only; the archive-type mismatch is a concrete compatibility defect, not a confirmed crash stack diagnosis.

- **Exact Native Package Round Trips Require Retaining the Whole Archive**:
  - **Trap**: Reconstructing a MarginNote package from normalized MarginGraph models drops native notebook settings, unknown fields, archived object payloads, and media metadata. SQL integrity and our importer round trips did not establish compatibility. The user required byte-identical exports of three native references. Ahrens also contains two book-config records but only one bundled PDF; the single-extracted-file fallback incorrectly assigned that PDF to Rock as well, causing identity migration during deduplication.
  - **Rule**: Schema version 5 retains original .marginpkg bytes with a snapshot of relevant document content, topics, cards, and links. Export the retained bytes only while that state is unchanged. Ignore recency/viewport changes and canonicalize unordered book attachment lists; actual content edits invalidate reuse. Do not retain a merged package when extra cards or remapped topic identity make it a different notebook. Restrict the single-file document fallback to a single book record, and open a physical imported document rather than a placeholder. Tests must verify whole-file byte equality, not just selected fields, and verify an edit invalidates reuse.
  - **Verified**: With user approval to replace the matching notebooks (a recovery database snapshot was saved first), reimported Ahrens, Adler, and Save the Cat through the built-in library UI. Restarted, switched back to built-in, and exported all three through the shelf menus. Every output matched the original ZIP byte-for-byte, SHA-256 and every archive entry included. The live test exposed attachment-list reordering as a false invalidation; canonicalizing it fixed the real path. PDF/mind map and reader More-menu containment were verified in the final build. All 207 tests and both mandatory checks passed. Exact preservation applies to unchanged imported packages; newly authored or edited notebooks still use reconstructed export and their native MarginNote compatibility is not established by this result.

- **Keep Native History State Separate from Recency**:
  - **Trap**: Reconstructed exports populated ZTOPIC.ZHISTORYDATE with topic.updatedAt. The user reported Homo Deus importing without a crash but being marked archived, whereas byte-preserved Adler was editable. All three native reference packages leave ZHISTORYDATE NULL; our exporter had conflated this distinct field with recency.
  - **Rule**: Leave ZHISTORYDATE NULL for active reconstructed notebooks. Store recency in ZLASTVISIT and creation in ZDATE; do not invent history state from local modification dates. Retained original archives remain byte-identical.
  - **Verified**: Regression assertions cover NULL history and present creation/visit dates. A fresh built-in-library UI export of Homo Deus contains NULL history, all 224 notes plus its root, and passes SQLite integrity checking. PDF/map rendering and reader-menu containment were exercised. All 207 tests and both mandatory pre-commit checks passed. Native iOS editability remains unverified locally; do not equate metadata correction with a confirmed native import result.

- **Native Document Identity, Book Roots, and Palette Are Export Contracts**:
  - **Trap**: Homo Deus imported as an editable notebook, but its document/notebook navigation was detached. The reconstructed package reused a local 32-character hash for ZMD5LONG and omitted ZFORUMOWNER.bookGroupNotes. The bundled PDF's native identity differed. Native color index 7 is red, whereas MarginGraph uses it for teal; concatenating decimal color indices also breaks native hexadecimal suffixes above 9.
  - **Rule**: Compute the native sampled-file identity from the staged original document and remap export-only BookConfig, topic attachment, card book hash, and bookGroupNotes keys consistently. MarginNote's BookMd5FromFileHandle uses MD5 of the bytes before its 64 KiB chunk boundary (61440 bytes for large files), then MD5 of the last 8192 bytes followed by 8192 bytes centered at file midpoint. Files below 65536 bytes use their complete MD5 twice. This was checked against the installed native implementation and reproduced Adler's stored 64-character identifier exactly; it is not SHA-256. Map each book to its own existing root note, including separate book anchors for multi-document notebooks. Do not mutate local catalog identity. Map local palette hues to native indices and encode hexadecimal suffixes. When excerptSegments exist, archive separate native selection records within one merged card instead of flattening their text and rectangles into one selection. Existing cards without stored segment boundaries retain their combined excerpt and rectangles.
  - **Verified**: Fresh built-in Homo Deus UI export retained 224 excerpts plus its root; an independent sampled-hash calculation matched the packaged PDF, BookConfig, topic, all cards, and root mapping. Its 61 teal cards now use mbooks-annotationa. Tests cover hash fixtures, short-file identity, native root metadata, multi-document root/card ownership, merged selections on different pages, and hexadecimal colors. All 208 tests and both mandatory checks passed. Live document/card navigation, PDF/map rendering, export, and reader-menu containment were exercised. Native iOS navigation remains unverified locally because the macOS installation is read-only; do not claim successful native navigation from these structural checks alone.

- **PDF Highlight Resolution Must Use the Editable Toolbar Palette**:
  - **Trap**: PDF color resolution searched all 16 rendering colors and assigned teal (7) and pink (8), although document/mind-map note toolbars expose only the first six swatches. Imported cards could therefore use colors unavailable in their normal editing controls.
  - **Rule**: Resolve extended source hues into the six primary toolbar colors before document-wide matching: teal/aqua to blue (2), pink to coral (3), and indigo to purple (4). Restrict distinct cluster assignments to six colors and use primary-palette fallback for additional clusters. Keep legacy extended rendering support for existing native content; avoid a destructive blanket recoloring of all stored notes.
  - **Verified**: Updated individual-color coverage and added a document-cluster regression asserting teal resolves to blue with all results in 0..<6. All 209 tests and both mandatory checks passed. The user-identified Homo Deus card was recolored through the third toolbar swatch and SQLite confirmed color_index=2. After rebuilding and restarting, live selection showed that swatch selected and the corresponding PDF excerpt blue; PDF/map rendering and contained reader menu were verified.

- **Import Sources Are Read-Only; Destructive Shelf Actions Require Confirmation**:
  - **Trap**: The plain-file import path built a PDFDocumentManager directly from the user's URL, stored that path, then PDFHighlightImporter persisted annotation cleanup to it. The original PDF lost its notes. A single shelf More-menu Delete also invoked database deletion immediately.
  - **Rule**: Stage plain imports in the active library's ImportedDocuments directory before loading/conversion or mutation. Use a unique subdirectory to preserve readable filenames without overwriting earlier imports; copy identity sidecars only into managed storage. For manual highlight import of legacy externally referenced PDFs, copy and reload the working PDF before cleanup and update the stored document path. Propagate staging failures visibly instead of falling back to writing the source. Resolve the canonical document after insertion to respect deduplication. Single-document shelf deletion must open a window-attached confirmation alert that names the document and notes affected, with Cancel as the Return/default action; only its destructive button invokes deletion.
  - **Verified**: Regression coverage imports annotated synthetic PDF bytes into a managed copy, converts highlights using in-memory SQLite, and asserts the source bytes/annotations remain intact, sidecars appear only beside the copy, and repeated imports cannot overwrite earlier copies. All 210 tests and both mandatory checks passed. Live import of the user-provided second Homo Deus PDF detected 892 highlights and created 226 merged cards; the catalog points inside ImportedDocuments. The source SHA-256 and modification time remained identical, with no new source sidecar, while the managed PDF changed. Card navigation, PDF/map rendering, and reader-menu containment worked. Clicking shelf Delete displayed the named confirmation sheet; Return cancelled it and the document plus 226 cards remained visible.

- **Exported Root Branch Defaults Must Match Native Framework Metadata**:
  - **Trap**: Reconstructed exports wrote ZZINDEX=0 for every card, so generated notebook roots defaulted to Tree. The user-provided Adler package's book root has ZZINDEX=4096 for its Framework setting.
  - **Rule**: Set ZZINDEX=4096 on generated notebook and per-book roots; leave ordinary cards at zero. Keep unchanged retained archives byte-identical. Assert native SQL root metadata separately from round-trip parsing.
  - **Verified**: All 210 tests passed, including both mandatory pre-commit checks and assertions for root 4096 versus ordinary-card zero. Fresh app UI export of Homo Deus confirmed root 4096 and SQLite integrity. PDF/map rendering and contained reader More menu were checked. Native MarginNote branch-setting UI was not verified locally because its macOS license is read-only.

- **Title-Only Card Frames Must Match Their Visible Headers**:
  - **Trap**: Title-only cards rendered a compact header but TreeLayout reserved at least 70 points and extra bottom padding. Connectors correctly used frame.midY, which fell below the visible vertical-edge center.
  - **Rule**: For nonempty title-only cards, reserve exactly the measured header height, including header padding. Do not apply body minimum heights or body safety padding to these cards. Preserve midpoint-based connectors and test layout frames against actual NSHostingView fitting heights for single-line and wrapped titles.
  - **Verified**: All 211 tests passed, including both mandatory performance/layout checks and the rendered-height regression. Fresh live external Rock Child Map 0 showed centered connections for Simplify, Choose, Chunk, and the wrapped concept card. PDF rendering and reader More-menu containment/dismissal were also checked.

- **Imported Note URLs Are Text References with Separate Display Labels**:
  - **Trap**: MarginNote stores references as a marginnote3app://note/UUID URL followed by blank lines and the linked title. Rendering that text literally exposed URLs and offered no navigation or editing.
  - **Rule**: Parse native URL/title references and Markdown note links without altering stored text on display. Render attributed hyperlinks through the app's internal deep-link handler, route selection to the target map layer and center the card, and show an unavailable-note message for missing destinations. The contained Note Links sheet edits title/destination and supports addition/removal using UTF-16 ranges applied from the end. Save through the existing card-update/undo path. Measure the displayed title rather than hidden URLs. Derive deduplicated text-reference edges only from cards in the same notebook and active map layer, and render grey dashed arrows in the connector canvas behind opaque card surfaces.
  - **Verified**: All 215 tests passed, including native/Markdown parsing, Unicode-safe create/update/delete database persistence, edge filtering/deduplication, and both mandatory pre-commit checks. Fresh external Rock UI displayed Basal Ganglia as blue underlined text; clicking it selected/centered the linked card and navigated its PDF passage. Dashed arrows were visibly obscured by intervening cards. The bounded editor's add/remove/title/destination/search/validation and Cancel flow were exercised without saving test edits to existing library content. Reader More menu containment and dismissal were checked. Saved CRUD is covered by in-memory tests; live save/undo was not completed after the user changed app state.

- **Linked Mindmaps Need Independent Preview Navigation State**:
  - **Trap**: Calling the main deep-link handler from a card hyperlink replaced the user's current selection and viewport immediately, preventing browsing references in place.
  - **Rule**: Card hyperlinks open a window-attached mindmap preview loaded from the destination's owning notebook. Keep cards, selected note, layer, fold state, viewport, and center requests local to the preview; expand destination ancestors locally. Follow further references inside that preview. Only the explicit Open in Main MindMap button invokes main-workspace navigation. Reuse the canvas for pan/zoom/layers and render the sheet within the main window's minimum dimensions. Closing must preserve the main map/PDF position.
  - **Verified**: All 215 tests passed, including both required benchmark/layout checks. Fresh external Rock testing opened Basal Ganglia centered in Child Map 0, followed Automatic habit within the popup, panned and zoomed to 120%, returned to the original linked note, and closed with the underlying map/PDF unchanged. Reopening and pressing Open in Main MindMap dismissed the popup and centered/selected Basal Ganglia in the main canvas. Popup controls and reader More menu were visually contained; reader menu dismissal worked.

- **Reference Lines Use Quiet Center-to-Center Geometry**:
  - **Trap**: Reusing curved branch geometry and dark edge arrows made note references compete with the hierarchy.
  - **Rule**: Reference links use a straight path from source frame center to target frame center, light grey at 35% opacity, and a 1.5-point dashed stroke. Draw them behind cards, including their endpoints; omit edge arrowheads. Branch connectors retain their hierarchy geometry.
  - **Verified**: All 215 tests and both mandatory checks passed. Fresh external Rock Child Map 0 displayed lighter straight reference lines passing behind intervening cards. PDF/map rendering and reader More-menu containment/dismissal were checked.

- **Directed References Need Visible Markers and Separate Collinear Paths**:
  - **Trap**: Straight center-to-center references overlapped when cards were collinear, and hidden center endpoints removed visible direction cues.
  - **Rule**: Draw references at 20% grey opacity with a 1.2-point dash stroke. Put a slightly stronger arrow on the approach to the destination, outside its rectangle and oriented toward it. Give overlapping collinear references deterministic parallel offsets with short straight joins to card centers. Use a canonical direction so reciprocal references separate consistently, and keep the paths behind cards.
  - **Verified**: All 217 tests and both mandatory checks passed. Geometry regressions assert distinct lane heights, preserved center endpoints, visible arrows outside target rectangles, and reverse-direction arrows. Fresh live Rock main map and Basal Ganglia popup showed faint separated reference paths and destination markers behind cards. PDF/map rendering, contained popup controls, and reader More menu containment/dismissal were checked.

- **Keep Structural Work Out of Mindmap Pointer Updates**:
  - **Trap**: Each drag update could re-project the active layer, scan parent relationships, parse text links, regenerate all reference geometry, and repeatedly traverse descendants while checking drop targets. Plain display text also built attributed strings unnecessarily.
  - **Rule**: Cache layer cards, ID/parent indexes, text-reference edges, and resting reference geometry when their inputs change. Recompute only reference paths incident to the moving card during dragging. Build a cycle-safe descendant exclusion/drop-target index once per gesture, throttle hover checks while keeping card movement immediate, and always resolve the final drop from the final gesture translation. Clear transient state and restore cursor rectangles on completion. Reuse compiled link regexes and return plain text directly when it has no note URL.
  - **Verified**: All 219 tests passed, including both mandatory pre-commit checks. A 1,200-card workload completed 600 hit-test/plain-text queries in approximately 50 ms; cycle/descendant exclusion has separate coverage. Fresh signed app testing used external Rock Child Map 0: main-canvas drag/drop and one Undo (Undo then disabled, Redo enabled), popup card dragging, pan/zoom, layer selection, PDF/map rendering, and contained reader More-menu opening/dismissal. These UI checks do not establish an exact frame rate.

- **Viewport HUD Layout and Drawing Must Be Independent of Map Extents**:
  - **Trap**: Bottom-left mode/zoom controls participated in the content ZStack's ideal size. Large scaled cards could enlarge that stack and push bottom-aligned controls below the pane. Pan/zoom also regenerated branch paths, transformed each path, recomputed scrollbar bounds, rebuilt the overview's colored card drawing, and recreated NSImage display objects.
  - **Rule**: Put the compact bottom-left HUD in a bottom-leading overlay on the explicitly sized viewport, as with the overview. Cache resting branch paths and content bounds on layout changes; update only branches incident to a dragged card. Cull by path bounds (not endpoint visibility, since a branch may cross the viewport with both endpoints offscreen). Transform the GraphicsContext once and compensate stroke/dash widths for zoom. Isolate static overview cards in an Equatable view without viewport dependencies. Cache successful display images by content hash per MediaStorage with an eviction limit; do not cache failed loads.
  - **Verified**: All 221 tests passed, including both mandatory benchmark/layout checks. Regression coverage checks crossing/offscreen branches, moving endpoints, hidden branches, and display-image object reuse. Fresh signed external-library UI testing opened Ahrens and Rock, exercised drag/drop plus Undo, panning, zooming, mode toggles, layer selection, PDF rendering, and reader More-menu containment/dismissal. Bottom-left controls remained anchored and clickable at 35%, 50%, 100%, and 172%. Rock Child Map 0 retained centered branches, dashed references/arrows, the Prefrontal Cortex image, and the overview. A computer-use timeout recovered; a subsequent CPU sample showed the main thread idle, so tool timings are not app frame-rate measurements.


- **Suppress PDF Footer Numbers in Both Selection Geometry and Extracted Text**:
  - **Trap**: Cross-page PDFKit selections include isolated footer numbers. Hiding their pixels alone leaves them in copied excerpts, while deleting digit strings from selected text can remove legitimate body numbers.
  - **Rule**: Detect number-only footer lines from each complete page, limited to its displayed bottom margin, and reject numeric fragments that share a row with other text. Cache detection lazily per page/document. Subtract the detected character ranges before deriving both highlight rectangles and normalized text, including handle drags, word selection, and marquee text. Render reversible masks in the existing mouse-transparent view overlay; never rewrite source PDFs or change crop boxes/annotations for this preference. Store the toggle by document identity. Keep utility controls fixed within narrow panes and let annotation tools scroll horizontally.
  - **Verified**: All 223 tests passed, including both mandatory pre-commit checks. Synthetic coverage checks three-page forward/reverse selection, Arabic/Roman/decorated footer formats, retained body numbers/footnotes, footer-only rejection, restoration, crop origins, document cache isolation, and unchanged PDF content/annotations. Fresh signed external Rock UI testing hid/restored footers, selected across pages 10–11, and copied/pasted the result into reader search: the paragraph joined without the intervening 10. Reopening Rock retained Hidden while Ahrens remained Visible. PDF/map rendering, scrolling/resizing, and reader More-menu containment/dismissal were verified at wide and narrow pane widths. Detection requires a text layer and an isolated recognizable footer number; stored-note cleanup and export behavior are covered by the following rules.


- **Export Footer Settings into the PDF Content, Then Recompute Package Identity**:
  - **Trap**: Reader masks, white annotations, and clipped Quartz redraws can hide footer pixels while leaving their text selectable in other PDF readers. Returning a retained original archive also bypasses the current document setting. Changing staged PDF bytes without updating the native sampled hash detaches the package notes from their document.
  - **Rule**: Keep the source PDF unchanged. When suppression is enabled, rewrite detected footer text-show operands in the staged PDF, preserving page coordinates, text/vector content, resources, annotations and navigation; add permanent content fills for image-backed footer pixels. Validate extracted text on every page before writing, and fail clearly for unsupported content rather than silently exporting selectable footer text. This formatting feature is not a security-redaction API. Handle split content streams and shared forms per invocation; PDF text matrices are not restored by q/Q. Bypass retained-archive export when transformation is requested, compute native identity from the final staged bytes, and remap all package references consistently. Snapshot each document's preference for folder exports. Run package generation off the main thread with an in-window progress overlay.
  - **Verified**: All 227 tests passed, including both mandatory performance/layout checks. Coverage includes selectable footer removal, retained body numbers and coordinates, shared forms, metadata/link preservation, original-byte preservation, visible-setting restoration, retained-archive bypass, mixed folder settings and atomic failure. Fresh signed external Rock UI testing exercised PDF/map rendering, the contained reader More menu, and an actual package export with progress feedback. Its PDF opened in Apple Preview with the footer absent; the 288-page rewrite passed full-page text validation. The exported notes database passed integrity checking and all 842 note records used the rewritten PDF's independently verified native identity. Native MarginNote import was not exercised. Detection still requires an isolated recognizable footer in a text layer; unsupported text layouts, encrypted PDFs and inline images on affected pages currently produce an export error.


- **Existing Footer Highlights Require Stored Note Repair, Not a Larger Pixel Mask**:
  - **Trap**: Hiding a footer left the padded edge of old highlight rectangles visible, and already-created cards still contained the footer digit between paragraphs. Exporting cleaned PDF bytes alone left the note text and selection records unchanged.
  - **Rule**: When hiding numbers (also when opening a document already set to Hidden), clean document-owned notes using detected PDF footer geometry and uniquely matched surrounding excerpt text. Never blanket-delete digits or reconstruct user prose. Remove entire padded footer-only rectangles, filter affected block selections, update segment text/rectangles and emphasis geometry, and preserve note/segment identities, titles, comments and unrelated body text. Skip ambiguous edited text and image excerpts. Scan a separate PDF instance off the main thread; compare original cards before committing to avoid overwriting concurrent edits. Persist the batch transactionally with one Undo/Redo action. Run the same cleaner on export-only copies so unopened documents export clean notes too. Showing page numbers restores their display, not the obsolete stored highlights; Undo restores the cleanup.
  - **Verified**: All 229 tests passed, including both mandatory benchmark/layout checks. Regression tests cover three-page Arabic/Roman/decorated footers, padded rectangles, merged segments, preserved user edits/body numbers/comments, ambiguous and footer-only excerpts, idempotence, in-memory persistence/restoration, and cleaned package note text. Fresh signed built-in Homo Deus UI testing repaired the exact reported “from 6 eating” note to “from eating” and removed its green footer rectangle. SQL confirmed both text and geometry; one Undo restored both, and Redo cleaned them again. Visible mode showed an unhighlighted 6, Hidden removed it, and clicking the remaining paragraph selected the cleaned card. PDF/map rendering and reader More-menu containment/dismissal were verified. A stale running executable initially survived a shortcut quit; explicitly quit through its app menu and verify the loaded executable inode matches the rebuilt bundle when UI results contradict the new code.


- **Replace Must Retire Unused Predecessor Documents in the Same Transaction**:
  - **Trap**: Notebook Replace deleted cards/topics but left the old document row. A package PDF with a different content hash and a filename-sanitized title (`:` versus `_`) bypassed title/path deduplication, leaving two shelf entries. Conflict handling also mutated earlier notebooks before later prompts could return Cancel.
  - **Rule**: Collect all conflict decisions before mutating the catalog. Apply replacements, merges, note/link/review writes and predecessor retirement in one transaction. Identify predecessor documents from the replaced notebook's book/card identities, not fuzzy title equality. Retire only when an incoming replacement document exists and no remaining cards, notebook attachments or last-document references use the predecessor. Keep its PDF and bookmarks; record retired paths in the library database so filesystem discovery cannot resurrect them. Explicit import clears that path's retirement. Preserve incoming replacement hashes rather than letting same-title insertion adopt an old shared identity. Automatic same-title synchronization must likewise preserve distinct documents still referenced by notes/notebooks. Return canonical applied topic/document identities to the caller.
  - **Verified**: All 232 tests and both mandatory benchmark/layout checks passed. New in-memory regressions cover sanitized-title replacement, unchanged source bytes, no rediscovery, explicit restoration, shared PDFs with identical titles, later-prompt Cancel and transaction rollback on invalid cards. The existing Homo Deus orphan entry had zero cards and no topic references; it was removed after a full library backup, preserving the surviving 231 notes and both physical PDFs. Fresh signed app testing showed exactly one Homo Deus bookshelf item, opened its PDF and mind map, verified the reader More menu remained inside the window, dismissed it, and returned to the single shelf entry. Replacement transaction behavior is covered by automated tests; the user's notebook was not reimported during UI verification.

## PDF Export Graph Depth and Tokenizer Cost
- **Trap**: Recursively serializing a PDF object graph can overflow the roughly 544 KB stack of a `Task.detached` worker, even with cycle detection. Long outline `/Next` chains, destinations, arrays, and page `/Parent` references create deep valid paths. The Homo Deus crash report showed this exact stack-guard failure in `PDFObjectWriter`.
- **Rule**: Reserve object IDs and enqueue dictionaries, arrays, and streams, then drain the queue iteratively. Keep identity deduplication and finalize page overrides before serialization. Regression-test long linked graphs on a detached worker, including backwards links, destinations, and preserved outline labels. Bound recursive content-operand nesting separately.
- **Trap**: Constructing arrays and calling generic `contains` for every PDF byte/token dominated debug export CPU time. Parsing every text operand as a number and materializing nested array members also wasted work.
- **Rule**: Use allocation-free byte switches for lexical classification, parse numeric operands only for relevant operators, and scan nested operands without creating unused strings. Preserve all-page extracted-text validation; faster exports must still remove footer text while retaining body text, vectors, navigation, and notes.
- **Verification**: On the same 360-page Homo Deus file in a debug build, PDF processing fell from 116.38 s to 13.03 s; the complete package with 231 notes took 14.92 s. A fresh live app export succeeded, with PDF/mind map rendering and the reader More menu checked. The full 233-test suite passed, including the background 4,000-outline regression and mandatory performance/layout checks.

## Cancelling the MarginNote import picker

The study menu imports the file or directory selected in its open panel. Return immediately when the panel is dismissed or has no selected URL. Falling back to the standard MarginNote database on cancellation can start a full import without a selection.

## Single-Package Imports Must Stay Scoped to the Imported Notebook

- **Trap**: A 132-note package had committed, but the importer still ran full-library discovery and repair on the UI thread. A stack sample showed SQLite reading unrelated card pages over SMB while collecting topic-to-book hashes. The shelf's old due-count query also read every card row.
- **Rule**: Apply a package directly through the importer transaction, including canonical document hashes and original-archive retention. Keep discovery and repair out of the explicit package path. Perform package reads, writes, and catalog loading off the main actor. Present conflict prompts on the main actor before the write transaction. Calculate due totals using the covering topic index and subtract future reviews, and check document paths only among candidate matches for the selected topic.
- **Verified**: The exact package completed on an isolated copy of the SMB library with about 18,700 existing cards. The app was idle by 25 seconds after confirmation and the PDF and mind map rendered. It preserved all 132 user note IDs and the original archive bytes. A second import showed the conflict prompt, and Cancel preserved the saved notebook. The reader More menu stayed within the window. The due-count query fell from about 50 seconds on the original library to under a second on the copy. All 255 tests passed, including the required benchmark and layout checks.
- **Follow-up profile**: On the same SMB library, repeating the topic counts, reading due card payloads a second time, and committing the first reader visit separately added variable latency after import. Package unpacking and parsing consistently took about 0.1 seconds.
- **Rule**: Count total and due notes together, and filter the loaded notebook cards using due IDs. Read the imported notebook, bookmarks, and shelf snapshot inside the import transaction while SQLite still has its pages. Save document recency in that transaction as well. Publish the workspace after commit and keep the original archive and SQLite durability guarantees.
- **Verified**: Instrumented replays went from 3.67–8.93 seconds to 2.34–2.43 seconds from package parsing through reader data preparation. The live app showed the imported PDF and mind map within 3.53 seconds, reopened the 132-note shelf entry, and kept the reader More menu inside the window. Note IDs, 11 link relationships, and original archive bytes matched the baseline. All 256 tests passed, including the required benchmark and layout checks.

## Org Export Uses the Notebook Snapshot

- **Trap**: Exporting the active canvas projection omits folded cards and other map layers. Raw excerpt lines can also look like Org headings or file directives, changing the parsed outline.
- **Rule**: Export the same complete, root-filtered card snapshot as the other notebook formats. Use explicit parents and the existing child-map projection, emit each note once, and preserve literal structural-looking body lines with Org example syntax. Keep the Org metadata in a property drawer and convert zero-based PDF indexes to one-based page numbers. Present text-export save panels as window-attached sheets and report write failures.
- **Toolbar sizing**: Count the enlarged hit-target frames, spacing, spacer minimum, and horizontal padding when adding controls to the mind map header. Their combined width must fit within the 320-point minimum pane. Otherwise SwiftUI centers the oversized row and clips the leading and trailing hit targets.
- **Verified**: All 236 tests passed, including the required performance and layout checks. Live Rock exports from the child map and the 320-point main pane produced identical files. Emacs parsed 471 unique note headings, matching every displayed notebook card. Cancel left no file. The final build rendered both panes, kept the reader More menu inside the window, and opened the existing Markdown save sheet.

- **Org-roam format**: Put the stable notebook ID at file scope and place all exported cards under one notebook heading. Use the notebook creation stamp and a lowercase, underscore-separated title slug limited to 60 columns. Keep PDF paths in the inherited Org Noter drawer only when there is one source document. For multiple sources, attach the matching path to the card. Bibliography references require a real citation key.

- **Package PDFs in external libraries**: Extract PDFs into the active library's managed documents beside its working SQLite database. Prefer the embedded copies over paths recorded by the source Mac. On Org export, copy legacy package PDFs out of the built-in Documents folder before relinking the catalog. When reusing an Org file, replace a known stale `NOTER_DOCUMENT` property only if the generated heading points to its matching replacement. Org Noter reads the entire property value, including literal spaces.

## Mind Map Toolbar Buttons Share One Layout

- **Trap**: A borderless SwiftUI menu applies native label insets and tint. Mixing it with plain icon buttons and giving actions different hit-target widths shifted the Share icon and broke the horizontal rhythm.
- **Rule**: Center symbols in the same 26-point icon frame and use 30-by-32-point plain button targets with uniform spacing. Give Share the same secondary foreground as Edit Card and Org Export in its default state. Host Share and Notebook Settings in the mind map pane's `InWindowPopoverContainer` and resolve their anchors from the triggers' actual bounds.
- **Verified**: Live Rock testing checked the alignment and inactive tint at normal and 320-point split widths. Share stayed inside the narrow pane, and Notebook Settings stayed inside the right window edge in MindMap Only. Markdown and Org opened their attached save sheets. Edit Card, search, outline, Back, settings dismissal, Split View restoration, and the reader More menu were exercised.
- **Optical alignment and spacing**: Centered symbols can still have different visible lower edges. Set the Share symbol to 12 points and lift it half a point within its fixed frame. Use the reader annotation groups' 6-point gap when space permits, and reduce only the gaps as the mind map pane approaches its 320-point minimum. Final live screenshots showed the Share, Edit Card, and Org glyphs ending on the same Retina pixel row at both widths. Share opened from outside the glyph, and the Share and reader More menus were contained and dismissible.


## Shared Ebib and Org-roam Files

- **Trap**: Re-serializing a bibliography can remove Ebib metadata and BibTeX macros.
  Replacing an existing linked Org export can destroy edited notes and create duplicate
  Org-roam IDs.
- **Rule**: Save a BibTeX edit against the current source range and reject a changed
  entry. Resolve existing bibliography records before ISBN lookup. Find literature
  files by their file-level citation key, preserve their Org IDs and hand-written
  content, and insert only card IDs that are missing. Keep PDF scanning and parsing
  off the main actor.
- **Re-exported card tags**: Match existing Org headings by card ID and add incoming
  tags while retaining the heading title and its Emacs tags. Append missing trailing
  hashtag comments to the matching MarginGraph heading and preserve the existing
  body. Repeated exports keep each restored hashtag once.
- **Reference layout**: Give the bibliography tabs a bounded height and allocate
  the remaining height to the list and detail panes. An unconstrained native split
  view can leave the list at the bottom of a tall shelf window.
- **On-device Reference checks**: Use the app-hosted StudyTests with
  `-isolatedStudyTest` and a temporary bibliography. Wait for the shelf
  to reload the file before focusing the search field. On the Mini the
  last row was visible before the keyboard and detail finished moving.
  Check the settled pane bounds before capturing the window. These checks
  complement the separate end-to-end UI automation suite.
- **Reference list viewport**: Clearing an iPhone landscape search restored
  41 matches but left the selected last entry below the visible list when
  the shelf header returned. A synchronous scroll during the filter update
  still showed rows 37–40. Reveal the selected match after layout using the
  filter and measured viewport as task inputs. Keep taps and manual scrolling
  independent of that task. Check the tab, action and row insets from the
  pane edge because a native list cell can include the row padding in its
  accessibility frame.
- **Reference header height**: A wide, short window puts Literature Folder
  in the file action row, leaving two rows above the detail pane. A taller
  window uses three. Check the available height as well as the width when
  verifying the restored selection beside the search field.
- **Reference selection during search**: Resolve the detail by citation key
  against the active file. Filter only the list. On Mac, searching down to zero
  results leaves the selected entry and Study actions open. Exercise that state
  across rotation on iOS and clear the search to check the selected row returns.
  Give the search completion button its own identifier because the keyboard
  can expose an offscreen Done key with the same label in landscape.
- **Reference details and Study actions**: A resolved target may have both
  a notebook and a granted PDF. Use the shared primary action to open the
  library document first, then offer an attachment import, then open a
  standalone map. Keep the link and locate buttons together when the mobile
  copy action needs a second row. Check the action again after returning
  from an import so the reader reuses the newly linked document.
- **Reference study links**: Store notebook links in the active library by
  bibliography path and citation key. Update topics in place to keep their links.
  Org export updates the resolved entry in its own bibliography, preserving existing
  attachments. Use the standard Study workspace for linked references so the PDF
  and the notebook open together, and keep the selected citation when returning.
- **Reader bibliography access on iOS**: A saved link identifies a file
  and key. Only read through a matching Reference tab’s Files URL or
  resolved bookmark. Resolve links without selecting a tab, and compare
  attachment paths without opening them. Keep the notebook citation editor
  separate from the document’s read-only Linked BibTeX panel.
- **Reader bibliography lookup**: Resolve saved citations using the active
  document’s book hash, and use notebook-only links for single-document notebooks.
  An exact PDF attachment path can identify an entry in an open bibliography.
  Load bibliography files when the reader opens the attached sheet to keep
  lookup off the document-opening path and preserve the reader position.
  Use the shared MarginNote hover tooltip inside each reader’s tooltip
  container, and keep the toolbar above the document tab strip.
- **BibTeX field editor**: Keep field identities and original UTF-8 source ranges
  while editing. Reuse the BibTeX lexer and patch only changed names, values, and
  separators. Unchanged macros and LaTeX groups must survive, even when their
  expanded values are displayed in the form. Keep coordinated saving and the
  unchanged-entry check for edits made concurrently in Ebib.
- **Multiline BibTeX values**: A rounded macOS TextField can accept line breaks
  while displaying only one line, even with a vertical axis. Use a wrapping
  TextEditor with bounded height so titles, abstracts, and pasted notes are
  readable without pushing the editor actions below the sheet.
- **Field suggestions**: Use the draft entry type for suggestions and exclude
  existing names case-insensitively. Treat suggestions as a convenience and
  validate custom names with the same rules used by the saved draft. Keep the
  picker within the editor sheet so the form and its scroll position survive.
  Derive a valid default from the filtered results because SwiftUI List can clear
  its selection while the rows change. After closing the picker, focus the new
  value editor once its row exists.
- **Reference search controls**: Share the clear button and focus behavior between
  the bibliography list and field picker. Reserve space for the button within
  the search bar and keep picker key handling on its input field.

- **Markdown and OPML hierarchy**: A filtered notebook snapshot can omit a card’s parent. Promote that card to a root. In a parent cycle, cut one edge within the cycle so the attached branches keep their nesting. Verify every supplied card is emitted once.

## Replacing a Reader PDF with Existing Notes

- **Trap**: Reimporting a revised PDF can compute a new book hash, detach page
  excerpts or bookmarks, or let a later library scan rediscover the old file.
  The catalog's page total can also differ from the active PDF.
- **Rule**: Compare page count, crop bounds, and rotation against the existing
  PDF. Store the revised bytes in a managed directory skipped by discovery.
  Update the path and page count in place, and retire the old path in the same
  transaction. Keep the document ID, book hash, folder, and all study data.
  Reload the PDFKit document and outline in the existing reader.

- **Restoring a replacement**: Record each replacement's immediate predecessor
  in the catalog transaction. On restore, consume that history entry, retire the
  displaced path, and clear retirement for the reactivated path in the same
  transaction. Revalidate page layout before switching. Recover older replacement
  history only when the active PDF is a managed revision and a single retired
  PDF with the same book hash identifies its predecessor. Keep history lookups
  off the document-opening path.
- **Discovery aliases**: Standardize both catalog and enumerated paths before
  comparing them. A restored PDF stored under `/var` can otherwise be rediscovered
  under `/private/var` as a second document.
- Restore and Redo move the same history entry
  between backward and forward history while switching the catalog path in
  one transaction. A successful new replacement clears the document's forward
  history without deleting PDF files. Validate the target again before switching.
  For older restores, recover redo only from an unambiguous retired managed PDF
  whose active document is back on its original path.
  Folder repair must keep catalog placement on both sides. Consult the
  active redo record when the restored file is outside managed storage.

## Moving Documents Between Libraries

- **Trap**: Deleting a shelf document can remove the wrong notes from a shared
  notebook. Discovery can also add the source file back after a move.
- **Rule**: Resolve note ownership by exact book hash or an unambiguous legacy
  prefix. Move the whole notebook when all its content belongs to the selection.
  In a shared notebook, move the matching cards and keep unassigned cards in the
  source. Preserve card IDs, bookmarks, review schedules, and links between
  moved cards. Drop graph edges that would cross libraries.
- **Rule**: Stage copies under a hidden destination directory and retire the
  source paths in the source catalog transaction. Recheck retirement when
  discovery registers a file. Commit the destination first so an interrupted
  source commit can leave duplicates without losing notes. Remove the original
  PDF only after both catalogs commit, its identity still matches the copied
  file, and no current document or reachable replacement history uses the
  original path. Preserve backup, out-of-library, and shared originals and
  report PDFs that stay on disk. Reject destination conflicts before overwriting
  any records. Keep managed moves out of title-based deduplication and folder
  repair.
- **Rule**: Host shelf menus over the shelf viewport and clamp them on both
  axes. Flip the bottom selection menu above its trigger.

## iPhone and iPad storage and testing

- **Trap** — App container paths can change, and a Mac database may refer to
  files outside the mobile sandbox. Copy a standalone SQLite snapshot into a
  new library, resolve local sources by stable document ID under the current
  container, and retain the original book hash when reconnecting a source.
  Keep schema migrations shared even for features with desktop-only UI.
- **Trap** — An iOS build can compile but fail installation when a generated
  Info.plist lacks a bundle version. Keep both project and marketing versions
  set. Exercise installation and interaction on both phone and tablet using
  the shared Xcode scheme. Keep UI fixtures separate from the user's library.
- **Trap** — An in-memory fixture database still leaves imported PDFs, media,
  secondary libraries and catalog preferences on disk. For debug launches
  with `-isolatedStudyTest`, route these through `LibraryStorage.current`.
  Reset only the dedicated scratch directory and preferences suite once
  per process, since the runner can terminate the app without teardown.
  Opening a second window must preserve the current fixture. Never infer
  ownership of old Application Support directories from UUIDs or missing
  catalog entries.
- **Trap** — SwiftUI can show both the title and symbol of a toolbar-style
  button in an ordinary HStack on iPhone. Use icon-only labels with accessible
  titles for compact navigation and check the rendered row. A passing tap
  test alone will not reveal wrapped neighboring controls.

## Portable libraries and image excerpts

- **Trap** — SQLite paths are meaningful only on their original machine.
  Transfer a consistent snapshot plus Sources keyed by uppercase document
  UUID and referenced Media files. Keep book hashes intact, rewrite paths
  only in a restored Mac copy, and reject linked inputs. SQLite needs local
  locking, so finish the snapshot locally before copying it to Files.
- **Trap** — Display coordinates and PDF page coordinates differ for
  rotated pages. For raster excerpts, normalize the selection against the
  actual fitted preview and crop that same image in pixel coordinates.
  Store the PNG using the desktop SHA-256 filename convention.

## Mobile deck management

- Keep selection IDs on the notebook picker so searching or navigating
  between notebooks preserves pending choices. Attach the save action to
  the navigation stack so it remains reachable in each notebook.
- Deck membership and review schedules have different lifetimes. Remove
  membership through the deck API. Keep the card and its schedule for
  other decks and notebook review. Record a grade and the review timestamp
  together so a failed write cannot advance just one of them.
- A populated multiline SwiftUI text field can lose its placeholder in
  the accessibility tree. Give the card title a persistent label and
  identifier and verify the value after reopening an existing card.

## Mobile search and page navigation

- Keep the desktop bookmark key (document hash and zero-based page) when
  switching notebooks. Display one-based labels only at the UI boundary.
  Propagate failed SQLite writes before refreshing the saved page list.
- Debounce shelf searches, bind each request to the active library, term
  and result limit, and discard canceled results before updating SwiftUI.
  Resolve a selected card in its notebook before navigating to its source.

## Mobile bookshelf folders

- A folder move changes catalog IDs only. Preserve the sandbox source
  keyed by document UUID. Assign the folder inside the import transaction
  for a new document and preserve the existing location on a duplicate.
- Make malformed parent chains browsable without writing repairs on open.
  Validate moves against the stored parent chain inside the transaction,
  including cycles and destinations removed since the picker appeared.
  Delete a folder and promote its children in one transaction.
- Generate small covers from local PDFs on a serial actor with a bounded
  cache. Reload reading positions when returning from the reader. Record
  recent opens only when the source actually loaded.
- SwiftUI list buttons can tint secondary metadata a faint accent color.
  Use dynamic label colors for book titles and reading positions, and a
  separator stroke to distinguish white PDF covers from the row background.

## Mobile formatted notes

- Match desktop RTF fragments in order against searchable note text,
  including repeated text and unformatted gaps. Preserve original bytes
  when the draft is unchanged. Reject unrecognized or mismatched fragments,
  tables and embedded objects for editing. Verify the serialized text before
  replacing the draft, then persist both representations on card save.
- Keep one UITextView per draft so SwiftUI updates do not reset selection,
  marked text or typing attributes. Scope UI tests to the presented editor's
  navigation bar when the underlying card also exposes a Cancel button.
- Decode compact previews off the main thread and keep review prompts plain
  and masked. Never display an unmasked rich answer before reveal.

Give the editor formatting buttons stable accessibility identifiers.
On iPad a label-only Bold query can return a button with an empty value.
Target the editor identifiers when checking the saved formatting state.

### Transferring converted books to iOS

The desktop catalog can retain the original ebook format after conversion.
When packing a mobile library, look for the catalog PDF or the active
Documents/<md5>.pdf rendering. Preserve the catalog format and digest.
A different layout variant can shift page anchors, and raw ebook bytes
cannot be opened by PDFKit. Check the PDF header before copying a conversion.

Check the Mac helper in both directions when a mobile reader supports
a new source type. The iOS folder test kept the DOCX, but the Mac helper
silently dropped it while copying the PDF. Exercise pack, restore and
repack with the actual Word fixture and compare both files byte for byte.
Mac uses the docx catalog type for legacy .doc files too. Keep those
PDF-only so the mobile reader never offers to reflow a binary Word file.

### PDF card navigation on mobile

A transferred PDF can have a book ID, page number and excerpt with no
coordinates. Compare the Mac and mobile readers on the same transferred
PDF. A visible map card and a working page jump can hide a missing mark.
Group these quotes by recorded page and reuse the normalized PDF text
and UTF-16 offsets for each group. Keep unresolved results during the
annotation refresh. A layout update must never trigger a new book scan.
Keep whole-book matching for EPUB reflow separate because pagination
can change there.

Only recover a unique match on the recorded page. Respect invalid
endpoints, explicit rectangles, media and separate passages.
Use the same lines for display, taps, handles and merging. Leave the
original PDF and database untouched until an edit, then check undo.

An imported image can accompany a real PDF passage even without a crop.
Verify the source PDF hash and the actual readable selection against the
stored excerpt before offering taps or resize handles. Never infer a crop
for import deduplication. Keep the original crop as a hit target when one
exists. Leave whole-page OCR, ambiguous quotes and reflowed image links
alone. Check the original package and an edited round trip. The exporter
may fill an absent end page with the start page.

Use valid desktop excerpt segment rectangles first, with legacy highlight
rectangles as fallback. Build the page hit index alongside the annotations
and clear both together. Convert taps through PDFView into page coordinates
at the current zoom. Prefer exact hits over nearby lines, deduplicate by card
and let the reader choose overlapping cards. Keep the current page when
opening from the PDF. A multi-page card can start several pages earlier.

A PDFView can survive switching away from Read. Remove its recognizer when
SwiftUI dismantles the surface. Present the editor after a picker dismisses
so two sheets do not compete for the same presentation.

A stationary hold on an existing highlight can trigger both PDFKit word
selection and a simultaneous tap recognizer. Reject held touches before
the tap finishes. Test by saving an excerpt, pressing on it to select a
word, saving a second excerpt and choosing between the overlapping cards.
Wait for the sample notebook before navigating the shelf in UI tests.
The folder button can appear while the initial import still disables taps.

### Selective mobile PDF annotation import

Scan a separate PDFDocument from the source URL on a worker actor. The
reader document contains transient app highlights. Check cancellation per
page and annotation, and write only the confirmed cards in one transaction.
PDFKit normally reports quadrilateral points relative to annotation bounds.
Convert each group of four points to page space before selecting text. Keep
disjoint regions separate so intervening paragraphs stay out of the excerpt.
Check for old enclosing rectangles as well as the complete line set and
comment on repeat scans. Text notes belong to the page and should not mark
the text beneath the note icon. Verify with a PDF written and reopened by
PDFKit and with a second scan after saving a subset to SQLite.

Use full-row selection buttons for the preview. Tapping the label of a
SwiftUI switch in a list can leave it unchanged even when XCTest reports a
successful tap. Assert that Import becomes enabled after selecting a row.

### Mobile card references

Edit explicit CardLink records independently of groupNoteId and mindLinks.
The latter can encode imported branches and child maps. A nil one-way label
can participate in legacy recovery, so use an empty string when clearing a
reference label and preserve untouched records exactly.

Keep incoming and outgoing links in the card draft. Compare the original
incident links with storage before applying changes in the card transaction.
Validate changed endpoints, preserve unrelated records and keep Cancel free
of writes. When following a link, queue the target ID and resolve it against
the refreshed notebook after the editor sheet dismisses. This also reuses
the reader's PDF and media navigation.

A tap in a trailing-aligned text field can put the insertion point at
opposite ends on phone and tablet. For persistence tests, verify that the
edit appeared and compare the reopened value with the edited field after
the same whitespace normalization used on save.

### Mobile freeform map coordinates
- A freeform drag or reset used to save coordinates without entering
  notebook history. Undo could reverse an earlier text edit instead.
  Record one MapMove on release, including resets to a nil position,
  and skip no-ops. Build both placements from the stored card to avoid
  persisting the parent projected by a child layer. Keep raw link data
  intact when the move does not change it. Check the expected position
  before applying history so another window's move wins a conflict.
- A coordinate change should not open a source document. Refresh the
  moved card and preserve the zoom. In Move cards, follow the active
  move handle on undo and redo even after the user taps another card.
- The shared tree uses saved positions for ordering and column hints. Keep
  its frames for automatic mode. In freeform mode use the displayed frames
  for both connector paths and card hit areas. Resolve overlapping imports
  for display only. Never bulk-save the resulting offsets.
- Give the scaled canvas half a viewport of scrollable space on every
  edge. This lets the reader center even the first or only card. Measure
  the projected canvas origin inside that padding for the grid, overview
  and floating controls. Remove the padding before converting background
  taps and drop locations into canvas coordinates. A freeform drag uses
  a translation, so divide it by the zoom alone. Keep drag state local
  and update only the moved card on release.
- Keep the paper still when a freeform edit changes the height of the
  controls. Reapply explicit focus after a pane-width change. SwiftUI
  aligns the same anchor in the identified view and the viewport. A sheet
  and its keyboard can change that viewport while the note is being saved.
  Remember the touch in pane points, then restore it using the laid-out
  scroll view when the freeform editor dismisses.
  [ScrollViewProxy.scrollTo](https://developer.apple.com/documentation/swiftui/scrollviewproxy/scrollto(_:anchor:))
- Launch arguments can override a mutable AppStorage preference on refresh.
  In UI tests select the desired layout through the visible control and
  measure the displacement at a non-unit zoom.

### Portable PDF versions
- Desktop history keys are absolute paths. Mobile keys are document-scoped
  filenames because the sandbox root can move on update. Share the geometry
  checks and transactional history transitions without converting a mobile
  key to an absolute URL. Resolve only names belonging to the current book.
- Preserve the stable document ID and hash. Compare the actual PDFs, show
  both pages for visual inspection, and recheck the current catalog path
  inside the commit. Equal geometry cannot detect reordered text.
- Keep the portable active file at Sources/<document ID>.pdf for compatibility.
  Copy reachable predecessors and redo files separately. Rebase both ends of
  every history edge when crossing platforms. Resolve assets from the exported
  snapshot so concurrent replacements cannot change which bytes it describes.
  Restore Mac hash sidecars since revised PDF bytes have a different digest.
- Keep the confirmation action in the sheet toolbar. A long comparison
  form on iPad can put the last row outside the visible sheet. Bound the
  thumbnail height and offer full-page zoom for detailed checks.

### Mobile PDF passage editing

- Use NoteCard.effectiveSegments for legacy cards. Its fallback uses the card ID, so opening an older multi-page highlight needs no database rewrite and SwiftUI bindings keep a stable identity.
- Keep passage geometry and separately edited aggregate text independent. Rebuild the page range and deduplicated rectangles when geometry changes, retain legacy aggregate anchors when individual coordinates are missing, and check each passage when matching an imported PDF mark.
- Resolve an exact book hash before accepting an unambiguous legacy match. A card has one source book. Copying text to a title or notes must leave its anchors alone.
- Hand off the selection picker draft from sheet dismissal. Keep passage edits in the parent draft until save and pass the requested rectangle through the reader callback so opening a later passage does not jump to the first highlight.

### Mobile notebook panes

- Measure the available notebook area. An iPad window can be narrow and a landscape phone can fit two columns. Keep separate width and height fractions, clamp them to usable pane sizes at display time, and preserve the document share when swapping sides.
- Keep transient drag translation inside the grip overlay. Use global translation so the preview cannot move its own coordinate system. Only commit the fraction on release. The guide line must ignore touches outside the handle.
- In the iOS 18.1 simulator, transparent, disabled pane descendants still appeared in the UI test tree after applying accessibilityHidden to their container. Remove inactive panes and retain the PDFView, player, map zoom and outline query in the notebook owner. A retained outline filter must not expand folded branches in the map.

### Recognizing text on mobile image cards

- Recognize only the selected crop or the stored image. Use the same orientation-aware ImageIO thumbnail path for display and recognition, bound the decoded dimensions, and run Vision off the main actor. Keep the original image bytes and page anchor. Store reviewed text in the ordinary excerpt field so search, review and portable libraries use it.
- A SwiftUI navigation destination can run its task again after returning from a language picker or enlarged preview. Track a completed scan separately from the chosen language. Only an explicit retry should replace corrections. Ignore canceled results.
- Keep the recognition action above the asynchronously loaded image in the card form. A tall image can move controls below the visible sheet after the editor opens.
- In the Mini’s 640-point form sheet, rows below a tall preview and multiline editor may not enter the accessibility tree until scrolled into view. Put the append/replace choice first so it is visible alongside Apply.
- The default iPad confirmation dialog can hide its question and cancel action. Use an alert with explicit keep and replace actions when rerunning recognition could discard corrections.

### Portable notebook citations

- The shared database skips schema setup when user_version is current. Add new tables to the upgrade path and advance the version. Test an existing in-memory schema as well as a fresh library.
- Desktop reference links point to a bibliography path. A mobile Files selection may only grant temporary access. Save a self-contained notebook entry in SQLite, expand parsed macros and omit the old attachment field. Keep desktop reference links intact.
- Parse catalogs, match identifiers and inspect a separate PDFDocument off the main actor. A local inspection must not trigger network lookup. Offer ISBN lookup separately and let the reader review the draft.
- Notebook ISBN lookup must leave the active bibliography and selection
  alone. Include the picker’s parsed entries and skip the same URL when
  reading the open tabs. Counting one file twice turns a unique local hit
  into an ambiguous match and can trigger an unnecessary online request.
  Reserve keys from all sources while editing the portable copy.
- Give editable multiline SwiftUI fields a stable accessibility identifier and label. An empty field found by placeholder can stop matching the same XCTest query as soon as it gains focus or receives text.

### Mobile study schedules

- Share the grade mapping with the Mac. Hard has quality 2 and resets repetitions. A numeric shortcut is the display position, not the scheduler quality.
- Deck membership initializes an ungraded review_items row. Use last_reviewed to identify returning cards, and distinguish an absent schedule from an initialized one when undoing a grade. Restore the group timestamp in the same transaction. Compare persisted values before undo so another session’s newer grade survives.
- Filter synthetic roots against the complete notebook before selecting due cards or deck members. Count the library by unique card, independently of overlapping deck memberships. Keep large notebook decoding off the main actor and look up individual schedules by indexed card ID.
- Use a separate PDFView or player for review previews. Returning from a passage should preserve the answer and leave the main reader’s position alone.
- A continuous PDF preview can expose the requested text while still reporting the preceding page. For review, use single-page mode, lay out the mounted view before navigating and explicitly select the passage page. Test the page number after opening, paging away and returning. Give the sheet’s page buttons distinct identifiers because the notebook controls behind it can remain in the XCTest tree.

### Drawing on mobile PDFs

- Convert touches through PDFView into page space, then translate the path into annotation-local coordinates. Use the inverse translation for eraser hit tests. Test off-origin crop boxes, rotation and a saved/reopened stroke.
- Preview transient input in a shape layer. Keep temporary notebook highlights out of the saved source by replaying net changes against a separately opened PDF. Use the existing validated revision switch, preserve unrelated annotations and skip a version when all edits cancel out.
- PDFKit can return an opaque annotation color after reopening a translucent stroke. Verify actual output by rendering a known marker over white and checking the blended pixel. The color component alone does not establish the displayed opacity.

### Mobile links between notebooks

- Parse excerpt and note references independently. A legacy bare URL can take its label from the following line, so joining fields first can swallow a separate destination. Apply replacements to the original UTF-16 ranges and keep styled preview edits separate from stored RTF.
- Derived text connections are for map rendering only. Passing them into the explicit link draft would mix two independent kinds of relationship.
- Resolve imported fragment IDs through cardForNoteLink, including after notebook recovery can merge cards. Dismiss the source editor before pushing a different notebook. Keep the source reader alive for Back and verify both the destination page and the return trip.
- A left-to-right connector crosses the text of stacked cards. Route mobile reference lines around the trailing edge inside the canvas inset, and back translucent card tints with an opaque surface.
- On the physical Mini, PDFKit accepted an initial jump before layout but stayed on page one behind the editor. Navigate to the page before its rectangle and replay the initial passage once on dismissal unless the user chose another. Verify the passage intersects the screen in addition to checking the page counter.
- In the Mini card editor, a swipe on an individual row can leave the last action unreachable. Scroll the containing form with a bounded retry and assert the button is hittable before tapping it and its confirmation.

### Child mind maps across Mac and mobile

- Preserve genuine child map anchors when filtering synthetic document roots. An anchor can be the only top-level card and still provide the only route into its branches.
- Build layer membership from both stored parents and imported mind links. Prefer the active map for shared branches. Break inferred edges first when these sources create a cycle.
- Use projected parents for layout only. Resolve edits, exports and PDF navigation against the full notebook. Update starting links in the same transaction as card creation or deletion, promoting surviving branches when a starting card disappears.

### Updating reference files from iOS

- Keep notebook citations independent of Files writes. Reacquire security-scoped access and coordinate each preview and save off the main actor. Re-resolve the Org destination and compare the original and proposed bytes inside the write operation. Reject stale previews.
- Apply nonempty citation fields to a draft made from the destination entry. Its source ranges preserve field spelling, unchanged macros and attachment paths. Never replace the whole entry with the portable notebook copy.
- A hidden undownloaded .org.icloud placeholder can hide the only matching note from an ordinary directory scan. Require a local copy before deciding to create a new Org node.

### Matching the Mac study workspace on mobile

- Resolve the initial workspace from usable window width. A wide window can show the map on the left and the source on the right, including a landscape phone. Keep explicit mode choices and independent pane orders through resizing.
- In a split workspace, selection navigates without covering the source. Resolve edit and branch actions against the stored notebook card. Keep the source visible on bookmark, chapter and passage jumps. Test both selection and editing.
- Share MarginNoteTheme directly. Its AppKit cursor is platform-specific. Palette indices are persistent data, including purple at four and orange at five. Preserve all sixteen imported colors.
- Bound a horizontal document strip to one row. Closing a tab uses the notebook exclusion table, leaves files and cards intact, and allows reattachment from the shelf.

### iOS export tests and the system share sheet

The share sheet can use a different language from the app. The same
Files action appeared as Save to Files on the simulators and 保存到“文件”
on the physical iPhone. Check the specific action in both export tests.
Opening a sheet alone does not establish that Files is available.

### Library management and action order

SwiftUI reversed the Libraries section on the iPad when the menu
opened above its anchor. Set menuOrder(.fixed) on the menu and compare
the rendered positions of actions on both the sidebar and header paths.
Check the Add Library menu separately. A menu item can exist in the
accessibility tree while it is outside the menu’s scroll viewport.

Keep library aliases and the startup preference keyed by library UUID.
The alias must leave the original name, database and source files intact.
Prefer a registered default at launch and fall back to the last active
library when it is absent. Opening another library must not overwrite
the explicit startup choice. Keep UI fixtures from changing the user’s
startup preference.

When testing an alias edit across rotation, wait for the input to reach
its new bounds and type again. XCTest can report an empty keyboard frame
when there is no onscreen keyboard. Check visible keyboard overlap and
exercise the Save button directly.

### Library navigation in short windows

A landscape phone can have 734 points of usable width even with a
compact vertical size class. Forcing bottom navigation there covered
the last 16 points of the first book’s action row. Choose the sidebar
by usable width. Reduce vertical spacing and let the sidebar scroll
independently when the keyboard limits height. Confine the selected
tab’s background to its bounds so it cannot bleed into the sensor inset.

Exercise both landscape directions with a selected book. Wait for the
tab frames to line up after rotation before measuring their positions.
The window and the controls can report different intermediate frames
even after XCTest reports the new interface orientation.

### Importing PDF highlights from the shelf

Resolve the destination with the same preferred-topic lookup as opening
the book. A reader import stays in the current notebook. Avoid calling
openBook while previewing, because it writes the last document and may
create a notebook even on cancellation. Keep new notebooks provisional
until confirmation. Show the destination before importing, verify the
document and relevant cards again inside the write transaction, then save
the selected annotations and notebook changes together. Route to Study
only once the sheet has dismissed.

Read the saved PDF on the scan actor. The live reader includes transient
annotations which must never become new cards. Test a partial import
through the cover menu followed by a repeat scan, a simultaneous change
and a failure during the second card write. Keep the audio and video
menus free of PDF actions.

### Deleting shelf selections

Use the explicit book and folder IDs for deletion. The list of books
for Add to Study includes descendants, so using it here can erase notes
from unselected books. Freeze the confirmation, count hidden selections
and revalidate the selected rows inside the write transaction. Resolve
exact hashes before unique legacy prefixes. Preserve standalone cards
even in a notebook with only one attached book. A transfer can carry
those cards with the book, whereas deletion must leave them intact.

Promote remaining folder contents in the same transaction as the note
and catalog changes. Test a late folder failure to verify rollback,
including notes and reviews. Keep source files intact and use isolated
fixtures for destructive UI checks.

After adding a toolbar action, inspect the rendered menu label as well
as its tap target. The SwiftUI Move to… menu can wrap inside an otherwise
single-row ViewThatFits candidate. Give the label and menu their ideal
width so compact controls take over before the text wraps.

### Adding shelf selections to study

Use the same notebook picker and database transaction on Mac and mobile.
Closing a tab records an exclusion, so appending a hash to the notebook
alone can leave a reattached book invisible. Read the current topic when
confirming, clear the corresponding exclusions, and save the ordered,
deduplicated tab list with the first selected book active. Test rollback
with a missing book after one of those exclusions has already been cleared.

Resolve folder contents through the repaired tree and include descendants
once, even if search also selected their ancestors. On mobile, defer
navigation until the sheet dismisses. Cancel must keep both the document
and folder selections intact. Exercise rotation between selection and
confirmation, including the compact picker and the folder move menu.
Keep page progress and totals in the reader. On the Document shelf,
check that the cloud action stays centered and the right menu remains
reachable. Verify the last cover clears the selection bar in landscape.

### Document shelf header and folder navigation

Share the visible header labels and selection artwork between platforms.
On mobile add the 44-point touch target outside each button’s background.
Keep navigation state outside ViewThatFits. Try the full path, then shorten
the back button before hiding ancestor links. SwiftUI can truncate even a
four-letter menu title beside flexible spacers. Measure the labelled rows
at their ideal width and give the current folder priority in the icon row.

Exercise the root picker, an ancestor link and the up button. Sort children
within the repaired folder tree so a missing parent or imported cycle cannot
make a destination unreachable. When toggling all search results, only
add or remove the matching IDs. Verify the hidden selection after clearing
the search.

Simulator startup can grow swap by several GiB before a test runs. Keep
the free-space guard active through boot and execution. If swap repeatedly
trips it, measure memory pressure and avoid running another build at the
same time. Preserve test evidence before cleaning generated data.
See [Apple’s memory pressure guidance](https://support.apple.com/en-ie/guide/activity-monitor/actmntr34865/10.14/mac/15.0).

### Shared library shelves

- Keep the sidebar labels, cover artwork, column bounds, gaps and margins in SharedShelf.swift, compiled by SwiftPM and the mobile Xcode target. Compare the rendered shelves at similar window sizes. Preserve two columns on narrower phones by reducing the outer margin first.
- Use the native toolbar label size in compact windows. A fixed 44-point image inside an iPhone navigation bar menu produced a visible button with no usable hit point.
- Resolve mixed folder and book moves against the current tree inside the transaction. Search can return both a parent and its descendants. Move the outermost selected folders and leave their selected contents attached.
- On the iPad simulator, XCTest sometimes computed a hit point of (-1, -1) for visible SwiftUI menus after switching shelves. Verify a direct tap first. For those menus, check the enabled state and window bounds, tap the center relative to the measured element, and assert that the expected actions appear.

### Reader document options

- Both pane menus use the current workspace layout for the View Mode checkmark. Keep the document menu’s layout choices available when both panes are visible. Only the extra Notebook Settings link depends on the study toolbar being hidden. Test the document menu inside a stacked phone pane as well as a side-by-side split.
- Share the document options rows and mode enum across platforms. Resolve the mobile toolbar anchor in the workspace so the menu can extend over the PDF without being clipped by the toolbar. Open above the compact controls and below the wide ones.
- Capture the page and selection before changing PDFKit display mode. Layout can publish intermediate page changes. Restore both on the existing document and verify tab round trips and version previews.

### Image cards in SwiftUI forms

- Attach the asynchronous thumbnail task to a stable container. Group can forward the task to the conditional child. Replacing a placeholder with an image then restarts the task, and clearing the image on entry can repeat the cycle.
- Key completed previews by library, media key and pixel limit. Keep an already loaded preview when the row reappears, discard cancelled results, and reserve “Image unavailable” for completed failures.
- Reopen the whole-page image card from a filtered outline on the landscape Mini. The thumbnail behind the editor can satisfy a simple existence check. Verify the large image stays in place across repeated observations and that the error row never replaces it.

### Shared mind map overview

- Draw cards and invert taps with the same aspect-fit projection, including padding and letterboxing. Keep the moving viewport separate from the card drawing.
- On iOS, ScrollViewReader aligns the same fractional anchor in the content and viewport. Normalize by scrollable travel on each axis. Preserve the canvas point under the pinch anchor and use the measured scroll origin for the overview.
- Keep overview visibility in the reader across Outline switches. Measure the footer before placing the overview beside it. Check narrow panes and distant freeform cards as well as compact trees.

### Shared map card actions

- The mobile map uses a long press to drag a branch. Expose card-copy
  commands through the selected card’s More menu and accessibility actions.
  The outline can use its row context menu. Keep copy text selection shared
  with the Mac and verify a paste into an unsaved card.

- Anchor the floating toolbar to the projected card in pane coordinates after zoom. Keep its buttons outside the scaled content and let only the overlay observe scroll position. Clamp above or below the card. Leave Mac hover hints unclipped and keep touch targets usable when the six swatches collapse into the color button.
- Use the notebook card for edits and branching. Map layout may infer a different parent. Recolor only matching PDF annotations and keep overlapping excerpts independently navigable.
- The deck sheet offers both explicit decks and notebooks. Only materialize a notebook snapshot when that destination was offered. Validate the source branch and commit deck creation, membership and review initialization together. Repeated additions must preserve scheduling history.
- Pass the card and available destinations together in the sheet item. With separate state, the first mobile presentation showed an empty list even though the notebook was available. Check the first presentation before creating a deck.

### PDF reading position during mobile resize

- Rotating a split notebook could move continuous scrolling from the selected passage on page two back to page one. Capture the visible corner in page coordinates before changing PDFView's frame, then restore it after layout. Use the actual visible page because the reader can navigate away from a selected card.
- Exercise rotation in both directions and after manual navigation. Check a manually zoomed PDF with a text selection separately, since a correct page number alone can hide a lost reading position.

### Shared reference editing

- Keep each field's identity stable when its name moves above its value.
  Use the available row width after reserving the remove button and scale
  the minimum text widths with Dynamic Type. Size the editor from the
  usable area above the keyboard. A default iPad sheet can offer less
  than the Mac's 630 pt width even when the window has room.
- Keep the single-line and multiline borders centered in 44 pt rows.
  The Mac minus button and its trailing inset share one wider tap area
  on mobile. Check that it does not overlap the text field. Keep the
  editable key in the same scroll section when pinning the header.
- When rotating with the software keyboard open, the value can retain
  focus below the scroll view. Bring the focused field into view when
  its viewport changes size. A rotation callback alone did not prevent
  clipping. In a short landscape form with 99 pt of scrolling space,
  put the metadata labels beside their controls when width permits.
  This fits two 44 pt rows and the divider. Rotate twice and inspect
  screenshots with the software keyboard visible. A field can remain
  tappable while the footer covers the bottom of its text.
- Keep the editor rows mounted when a stacked header grows during
  rotation. The lazy section dropped keyboard focus on the return to
  portrait, even though the draft and its accessibility identifier
  survived. Pin the header visually in tall forms. Test by sending text
  to the application without tapping again and checking its insertion
  point and the saved title.
- Arrange a field suggestion's name and description as a row only when
  both fit. The default iOS List can hyphenate a short field name such
  as location at accessibility sizes. Stack the description below it.
- Test a long active bibliography name after rotation and closing the last
  tab in an overflowing strip. The window can contain an offscreen tab's
  accessibility frame even when the tab extends under an adjacent button.
  Check the scroll view's bounds and the hit target.

- Keep the editable draft and field picker in the same view hierarchy through rotation. On a landscape phone the keyboard can leave only 130 points for the editor. Measure the available space and move confirmation beside search so filtered rows stay tappable. Restore the full layout when the keyboard closes.
- The editor and picker both expose Add Field. Use the picker confirmation identifier in UI tests and check an actual suggestion remains hittable after rotating with a query in progress.
- Preserve the original source ranges and locked key for desktop bibliography edits. Independent notebook copies expand macros, allow key edits, and omit attachment paths. Validate renamed fields too, since renaming bypasses picker filtering.

### Editing bibliographies in Files
- Preserve picker order and activate the first readable bibliography. On
  close select the first remaining file. Test with at least three tabs
  since closing either of two tabs always leaves the same destination.
  Keep notebook copies reachable even when the last bibliography closes.
- Resolve an ISBN against every open bibliography before making a
  network request. Match equivalent ISBN-10 and ISBN-13 forms. A unique
  match should select the owning tab offline. A different edition can
  share a title, so avoid a second title-only match on the online result.
  Reserve the keys from all tabs and review the draft before saving.
- The Mac empty Reference prompt occupies a 400-point column at the top
  left. The default iOS content-unavailable view centers itself across
  the entire pane. Check placement relative to the header divider.
- In simulator Files the export action can say Move, and its filename
  field can hide the extension. Verify the local destination and a unique
  basename before saving. Check the actual .bib tab after reopening.
  Use a stable identifier for the app's Done button because the keyboard
  can also expose an offscreen Done button.
- A notebook citation is an independent copy. Only that editor may freely change
  an existing key and omit desktop attachment paths. Direct bibliography edits
  lock existing keys and preserve source fields, comments and macros.
- Compare the complete original bytes inside the coordinated write. A macro
  outside an entry can change its meaning. Refresh the bookmark after atomic
  replacement and allow reopening through Files when a provider loses access.
- On the iOS 18.1 library screen, a nested SwiftUI fileImporter did not present
  even when attached to its button. Use a separately presented document picker
  for references. Exercise creation and reopening in Files as well as testing
  saved tabs, external edits and rotation with temporary bibliographies.

### Reference study links across platforms
- Keep the notebook picker selection independent of the filtered rows and
  the search field mounted during keyboard and rotation changes. In a short
  window, let a row tap or Done restore the footer. Check the heading, rows
  and buttons against the Mac panel insets. On iOS a full-screen cover's
  accessibility group can report the entire window even when the visible
  panel is narrower.
- Resolve saved notebook and document choices before automatic guesses. Share
  ranking and ambiguity handling, but check readability at the mobile library
  source URL because a stored desktop path may point outside the iOS sandbox.
- Treat BibTeX attachment paths as matching hints on iOS. Keep Files bookmarks
  for explicitly selected PDFs local to the app. Import only on the user's
  study action and keep the original bibliography portable.
- A study link belongs to a bibliography path and key in one library. Opening
  a map with a missing PDF must retain the preferred book hash. Reconfirming
  the same notebook must retain it too. Test returning to the entry and
  resetting to automatic matching independently of notebook citation copies.
- A real Files selection on the iOS 18.1 simulator returned to the list with
  no draft when only the sheet dismissal handler consumed a selected URL.
  Join selection and dismissal per presentation in either order. Exercise
  both From PDF and Locate PDF in Files, since a temporary URL in a unit test
  skips UIKit's delegate and SwiftUI presentation lifecycle.

### Opening Org literature notes from Files

- Present the template prompt at its content height. In the Mac app a
  one-line title gives a 470 × 120 pt sheet even though the minimum width
  is 420 pt. Account for the invisible part of the iOS touch targets when
  matching the visible button spacing. Keep the resolved note until the
  prompt finishes dismissing, then open the editable sheet. Cancelling
  Files must leave the prompt available without opening the editor.
- In the iOS 18.1 folder picker the underlying prompt can still expose
  Cancel to XCTest. Look for Cancel in the Files navigation bars, including
  the separate sidebar on iPad. A compact iPhone may require dragging the
  sheet down. Check that Files disappears and the template is tappable.
- Bookmark the selected directory and resolve the citation through ROAM_REFS
  on each coordinated open and save. A timestamped filename can change.
  Stop for duplicate matches or hidden iCloud placeholders before creating
  a note. Hold security-scoped access only during file operations.
- Apply the selected template only when creating a mobile note. Opening an
  existing note must preserve handwritten headings and the original Org ID.
  Recheck the name and exact bytes before replacing it and keep a conflicting
  draft available to share. Exercise the nested Files picker separately
  from tests that provide a temporary directory.

### Native MarginNote import on mobile

- Use the shared SQLite parser and hierarchy restoration. A native mind link
  can become a parent relationship and disappear from the reference list.
  Assert both the restored parent and the absence of a duplicate reference.
- Unpack only regular entries into a fresh staging directory. Check paths,
  sizes and CRCs. Never resolve a database-supplied absolute path on mobile.
  Register absent books under their own mobile IDs for Locate source. Ahrens
  contains two book records and only one PDF.
- Keep the original input separate from edited library exports. Activate a
  new library only after its files and transaction succeed. Isolated UI tests
  must leave the user's saved library list and active selection intact.
- Check both Add and Libraries. Open Outline on compact screens before
  looking for cards. Exercise the Files picker separately from fixture tests
  by saving a sample original locally and importing it again.

### Edited MarginNote packages on mobile

- Resolve the active version of each source through Library.source before
  staging. Snapshot the selected notebook or shelf records in a read
  transaction and release SQLite before copying and compressing files.
  Finish the temporary archive before presenting it for sharing.
- A native notebook needs a navigation root even when it has no excerpts.
  Distinguish the generated root from a user's title-only heading. Keep
  per-book branches and reuse their IDs based on packaged file hashes.
  Test two successive exports because the catalog hash can change on import.
- Flattened comments alone lose RTF and tag assignments. Write the ordered
  keyed archive and topic hashtag catalog too. Check missing images, nested
  folders, notes without documents and replaced PDFs by reopening the file.
  Keep the original archive separate for metadata the writer cannot rebuild.

### Importing into an existing library

- Match notebook IDs before comparing trimmed titles. Reject ambiguous
  matches before any replacement. Show all conflicts, require an explicit
  choice for each and recheck the destination when applying the choices.
- Stage native inputs and images outside the live library. Keep each original
  under a different directory even when the user imports the same filename.
  Install complete files without overwriting local bytes. Track only newly
  installed paths for cleanup if the shared database transaction fails.
- Mobile catalog hashes and native sampled hashes differ. Reuse an active
  source by exact content when there is one match, remap card and notebook
  hashes together, and keep distinct same-title sources separate. A missing
  package attachment is insufficient reason to retire a local source.
- Exercise cancellation after choosing Replace, mixed decisions, rotation,
  and a forced SQLite failure after file installation. Verify the real Files
  picker separately from the injected package used by UI automation.

### Mobile formatted note selections

- Keep one UITextView across toolbar width changes. Use typing attributes at
  the caret and transform the selected attributed runs independently. UTF-16
  selection offsets belong to the full note, while fragment offsets start at
  zero. Register the previous fragment with the text view’s undo manager.
- RTF may encode default black in a different color space. Compare color
  components before adapting ordinary text to the card theme. Keep explicit
  ink and paper together so highlights survive previews in dark mode.
- Check a mixed-size selection spanning emoji, save and reopen, then cancel
  another edit. Exercise both the inline controls and the narrow second row.
- Give the size label its intrinsic width. A compressed label can still
  report its value to accessibility. Render menu swatches as original
  images to avoid uniform template tint. On iPad the underlying card form
  also exposes Highlight, so scope palette taps to the visible toolbar row.

### PDF replacement and rendered ebook versions

- **Trap** PDFKit also displays locally rendered ebooks. Offering an external
  replacement there lets the visible edition diverge from the original book
  used for typography and export. The ink writer also creates a version
  using the replacement history, so a blanket restriction blocks saving
  annotations. Keep a separate entry point for verified annotation output.
- **Rule** Check the source document type on Mac and mobile for replacement.
  Cover the main and secondary menus, the version sheet and the operation
  itself. Allow restore and redo for saved ebook ink. Exercise a real PDF
  replacement and an ebook restore independently.

### Restoring passages on locally rendered EPUB pages

- **Trap** Native page numbers can point at unrelated material after
  conversion. Even two renderings of the same EPUB may have different
  pagination. A matching image caption does not describe the crop.
- **Rule** Find unique excerpts in the edition that the library will keep,
  before taking a write lock. Check PDFKit's selected text against the
  quote with layout whitespace normalized. Omit ambiguous anchors and
  limit image matches to page navigation. Recheck the active file before
  publishing a pending merge. Test a different local font size, repeated
  phrases, a cross-page passage and a layout change during confirmation.

### EPUBs in mobile MarginNote packages

- **Trap** A mobile EPUB has a UUID-named original and a separate reading
  PDF. Comparing the PDF can duplicate an existing book after reflow.
  Clearing only highlight rectangles still lets multi-selection cards
  serialize PDF coordinates through their excerpt segments.
- **Rule** Stage the original and render the reading PDF before taking
  the catalog write lock. Verify the original for package reuse and
  document matching. Keep an existing edition when importing the same
  EPUB. Strip layout-specific anchors on the EPUB card copies only.
  Inspect the exported SQLite highlight columns independently of import,
  and check a mixed notebook for preserved PDF selections.

### Exact document exports from mobile libraries

- **Trap** Rebuilding a native ZIP drops unknown fields and attachments.
  Reusing one solely because a book ID matches can discard a newer edit
  or include a second book. An anchored card can introduce a notebook
  even when the notebook's book list omits the document.
- **Rule** Compare the canonical Mac snapshot, including inferred topics,
  with the stored import state. Verify the source and original file with
  streaming hashes. Keep the verification record with the import and
  use the existing original on disk. For Mac transfers, stream the SQLite
  archive and verify the bundled source. Rebuild when the export changes
  scope or hides page numbers. Test byte equality after reading and reopen,
  then reimport an edited export and check its actual text.

### Opening a restored library on Mac

- A restored folder contains MarginGraph.sqlite, Sources and Media. Its
  catalog owns the shelf hierarchy. Running native backup discovery here
  moves every book under Sources and can remove missing documents with
  their cards. Open that working catalog in place even for a dotted folder
  name or an alias. Keep native backup and companion handling separate.
- Test the folder as well as the database file. Wait for any background
  scan, reopen the library and compare folder IDs and card counts. Include
  a missing source alongside an available PDF.

### Transferring native mobile originals

- A mobile package receipt only identifies an original. The SQLite snapshot
  cannot recreate unknown attachments from that receipt. Keep the direct
  Original/name layout and later import directories distinct even when two
  archives have the same name. Offer an explicit choice because originals
  can contain private or deleted material.
- Copy only indexed, regular files, verify their streaming SHA-256 hashes
  and reject links and path components that leave the import directory.
  Install the originals before resolving missing images. Test a round trip
  through the Mac helper with and without originals. Verify unchanged
  package bytes separately from the edited notebook and check rollback
  after a corrupt or missing input.
- Record the filename and optional import directory while enumerating.
  Foundation can list a child using a resolved path even if the parent
  came from an alias such as /var. Subtracting the parent component count
  can add Original twice or lose the filename. Exercise a library behind
  a shorter alias and verify the manifest and bytes of both copies.
  Keep rejecting symbolic links within the original imports.
- A temporary test library and a device's Application Support directory
  can have different path prefixes. Exercise the transfer in both places.
  Keep `-isolatedStudyTest` in the shared Xcode scheme's Test action
  so the host does not open the user's library. Suppressing all catalog
  reads and writes in an isolated process broke startup, recents and
  restore tests on the Mini. Keep the fixture catalog transient while
  allowing a test's dedicated UserDefaults suite to persist between
  Store instances. Verify the generated StudyTests launch arguments
  before running on hardware, and leave the Run action unchanged.

### Verifying images from native mobile imports

- **Trap** Native import converts an image to PNG and replaces its
  source key with a SHA-256 filename. Two revisions can share a source
  note ID and image name while containing different pictures.
- **Rule** Use the importer's note identity and picture field precedence
  to find candidates. Check the current card's digest against the bytes
  or the original PNG conversion. Skip mismatches and continue to older
  originals. Read only the notes database and referenced images. Test
  both a packaged sidecar and an embedded photo in a standalone database.

### Restoring previews in an existing notebook

- **Trap** An installed library can have completed metadata recovery and still have card images only in a retained archive. Repairing at import misses that library. Repeated thumbnail requests can also unpack the same large book while the user edits a card.
- **Rule** Share active recovery by library and notebook. Read a consistent snapshot on a separate read-only connection, publish complete files without replacing an existing image, and retry missing images on a later open. Check export and move before any preview has loaded. Verify a real rendered image stays visible as well as checking that its file exists.
  A recovered card on iPad settled one pixel lower between snapshots.
  The teal total changed by 71 pixels even though every changed pixel
  was on a one-pixel edge. Compare the masks in both directions across
  several samples so a disappearing or displaced preview still fails.

### Recovering card images during transfer

- Keep the card's current image key. Copy loose images first and unwrap
  binary property lists before writing the portable file. A retained
  package belongs to the matching book, or to one of its recorded
  notebooks for cards without a book. A tag or comment recovery marker
  says nothing about whether an image file exists.
- Scan ZMEDIA keys once and read only matching blobs. Extract the one
  notes database and referenced sidecars without unpacking the books.
  Test a missing last copy, a newer loose file, an unrelated document,
  corrupt archives, and two cards sharing one image.
- Open the restored folder and its SQLite file separately on Mac. Both
  must look in Media beside the working database. The original folder
  path only checked MarginNotes.sqlite.files, leaving the card blank even
  though opening the same SQLite file showed the picture.

### Recovering retained notebook metadata

- Recovery markers belong to a document. Update matching cards across its
  notebooks in the same transaction before recording success. A marker
  written after updating only the open notebook strands the others. Respect
  existing markers because missing tags can also mean deliberate deletion.
- On mobile, recover in the copied snapshot before exposing search or review.
  Keep notebook-open recovery for existing libraries. Stream the SQLite blob
  into temporary storage and use the checked ZIP reader for just the notes
  database. Leave unreadable or ambiguous packages pending for retry.
- Test rollback at the final marker, retry, reopening after a deliberate edit,
  and opening another notebook on the same document first. For visual font
  assertions use RTF with an explicit font from a real writer. A minimal
  fontless bold fragment can retain its bytes without showing a bold trait.

### Finding cards in a folded or zoomed map

- Match the active layer before pruning folded branches. Walk the normalized
  hierarchy and unfold only the projected ancestors required by the matches.
  Disable folding those ancestors during search. Keep the stored cards intact.
- Scroll to the scaled map origin using the viewport anchor calculation.
  Scrolling directly to a card ID ignores the canvas transform. Check distant
  matches at non-unit zoom, including the return to a visible ancestor.
- The iPhone scope Menu reported a valid frame but had no accessible hit
  point after selecting a result. A button with a scrollable chooser bounded
  by the map pane worked through the same sequence. Test actual selection
  and rotation in addition to checking frames.
- Keep the reader's search object lazy with StateObject. Eagerly allocating
  it in State made a deck NavigationLink repeatedly rebuild DeckDetail and
  Reader when entering a card. A main-thread sample caught the loop on iPad
  and both simulators timed out opening the editor. Keep testManageDeck in
  reader regression checks alongside direct map entry. Observation tracks
  individual search fields independently of StateObject ownership.

### Moving branches across Mac and mobile

- Two iPad windows can offer the same branch type. Clearing the local
  source before loading the provider let a foreign item consume the
  pending move. A late completion could also commit a superseded drag.
  Both failures reproduced with real item providers on the iPhone
  simulator. Compare the returned token and the active lift on the
  main actor, then consume the matching session before calling commit.
  Deliver the provider's completion on the main actor too.
- A pointer can leave the map and reenter it. Clear just the marker on
  exit. Discard the session when its canvas disappears, its resting
  frames change or the map stops accepting drops. Test an invalid parent
  drop followed by a valid reorder and a single Undo in both orientations.
- Resolve the final drop against resting frames. Reject the dragged branch
  and its descendants before considering empty paper. Convert the mobile
  drop point through the canvas scale once. Keep hover state in a separate
  overlay and let the system handle the drag preview and edge scrolling.
- Source-page sorting can silently reverse a manual cross-page move. Schema
  16 stores optional sibling order independently of source pages and freeform
  coordinates. Leave untouched groups on their existing fallback order.
  Tree and outline must both honor explicit ranks, including after undo.
- Compare the displayed snapshot with a freshly filtered notebook. Build
  writes from stored rows, since synthetic wrapper removal and child maps
  can project different parents. Preserve ordinary links, keep detached
  roots reachable in their layer, and check the stored ancestor chain on
  undo. Commit parent, fold, order and position changes atomically.
- A genuine title-only root can start looking like a legacy wrapper after
  adopting the last branch. Protect deliberately arranged roots. Test
  reopening, rollback, nested inferred links, concurrent edits and cycles.
- On iPad the small inline fold chevron could miss a tap inside the drag
  source. Keep the tree fold control separate on the right, like the Mac,
  and verify the child reappears before navigating away.

## Mobile moves between libraries

- Keep the Move to Library picker and transfer state in the shared sheet.
  On iOS, present it over the whole window so the sidebar cannot switch
  libraries mid-move. Keep the title and footer outside the scrolling
  region. When the 152-point list and description cannot fit together,
  use one scroll view and reveal the selection or conflict after resizing.
  Apply the panel shadow to the background shape alone. Check the last
  row in landscape and verify that a conflict can be corrected or cancelled.

- Resolve each source through the mobile library and store only its stable
  filename in the destination. A snapshot may contain an absolute Mac path.
  Carry both directions of reachable PDF history and remove transferred
  edges in the source transaction so a return move can restore them.
- Share notebook splitting and catalog commit order with Mac. Copy deck
  memberships before deleting source cards, since deletion cascades.
  Keep the deck identity when later batches join the same destination.
- Mobile images belong to each library. Check existing bytes, publish only
  complete files, and track newly installed files separately for rollback.
  Once the destination commits, retain its files even if source commit fails.
  Leave shared images and original import archives in place. Check identity
  before cleaning up document files after both commits.

## Mobile external notebook links

- On cold launch the database can resolve a link before the shelf reacts
  to the restored library. That reaction resets the navigation path.
  Acknowledge the mounted library after resetting the path and deliver
  only when it matches the active database. Keep pending links local to
  the receiving window and defer navigation while a sheet holds a draft.
- Exercise real scheme delivery from a separate process. On iOS 18.1
  XCUIApplication.open launched the app without reaching onOpenURL in
  this setup. Check a saved card on cold launch as well as a warm reader.
  See [Apple’s custom URL scheme guidance](https://developer.apple.com/documentation/Xcode/defining-a-custom-url-scheme-for-your-app).
- Bring the UI test runner to the foreground before sending each URL.
  SpringBoard rejected background requests even with the app installed.
  Exercise a link during editing and verify the draft survives until
  dismissal, then verify the queued destination appears.
- On compact layouts the map can open before the PDF pane exists. A
  SwiftUI geometry callback can precede PDFKit layout and lose the page
  jump. Replay the selected passage once after the PDF view attaches
  and has nonempty bounds. Cancel stale requests on selection changes.
- A selected map card can be hittable with only a sliver visible. Center
  again once the viewport has dimensions and assert that the canvas
  contains the card frame. Likewise scroll the editor’s last action clear
  of the home indicator and verify dismissal before tapping the map.
- Wait for the New card sheet to disappear before tapping the overlapping
  PDF text again. The tap can arrive during dismissal on iPad even after
  XCTest reports the app idle. [XCUICoordinate](https://developer.apple.com/documentation/xcuiautomation/xcuicoordinate)
  resolves the location dynamically, but does not wait for dismissal.
- Creating a notebook can persist the row but leave the shelf visible
  when navigation races the Create alert on iPad. Wait for the new topic
  in the refreshed catalog and for modal dismissal before pushing it.
  Clear the pending local destination when switching libraries.

## Fixed-page comic import

- Mac catalogs store CBZ as `comic`. Keep the archive separately from the
  rendered PDF so transfers, reconnects and sharing preserve the edition.
  Offer typography only for formats with reflowable text.
- Sort image paths numerically, skip archive metadata directories, and draw
  one page at a time. Preserve each image’s dimensions, resolution and
  orientation so scans and landscape spreads retain their shape.

### Following a MindMap selection in the Outline

A selected row may be outside the lazy stack's visible area. Use the
card ID for the row and scroll to it on selection and on first display
of the compact Outline. Leave the anchor unspecified so an already visible
row stays in place. Ignore a cleared selection or a row excluded by the
current folds or filters. Check both scroll directions and inspect the
row's selection trait, hit testing, and frame inside the pane.

On iPadOS 18.1 a tap at the center of a title-only card at 32% zoom
could reach the blank-paper gesture. The converted touch lay within
the card frame even when the native background view rejected it.
Resolve the paper touch in canvas coordinates before deselecting or
creating a note. Use the same activation path as the card. Test a tap
between adjacent rows as well as taps on the cards themselves.

### Selecting a filtered Outline result

The source PDF can jump to the correct page while the selected card has
no frame in the map. Resolve its folded ancestors in the owning layer,
including inferred child-map parents. Apply temporary fold flags only
to layout. Keep the original cards for editing and persistence.

A repeated row tap must request focus again even when the selected ID
is unchanged. Queue the request when compact Three View replaces the
map with the Outline. Deselecting on paper keeps the path and viewport.
When the filter closes that path, bring its remaining visible parent
back into view without selecting it or displacing another visible target.
Check both the card's position and selection after panning to a distant
child, then check the parent after clearing the filter.

On iPad the Outline keyboard can still be visible when the parent
returns. Restoring the old top-left corner during keyboard dismissal
can put the card underneath the layer picker. Scroll position updates
can also lag the resize. Carry the folded card's ID through the height
increase unless the user pans, wait for the scroll height to match,
and check both axes after the keyboard closes.

On Mac, a debounced saved pan can arrive with a repeated selection
and overwrite its new center. Capture the pending center before SwiftUI
change handlers consume the binding, and give it priority over pan
restoration. Check a rapid pan followed immediately by another click
on the same row in both scroll directions.

### Moving cards from the Outline

A search can expose a child whose folded map branch has no canvas frames.
Resolve Outline commands against normalized siblings in the owning layer.
Check that the previous sibling is visible and agrees with the notebook
order before offering indent or reorder. Keep canvas packing exclusive to
dragging. Share the snapshot check, parent and anchor updates, fold changes
and undo transaction. Exercise a filtered imported child, a stale snapshot,
and undo after indenting under a folded parent.

On Mac the old one-card indent made a genuine title-only parent disappear
when it adopted the last root. The legacy document wrapper filter saw a
single ancestor of every note. Use the shared branch transaction on both
platforms so the explicit root rank survives reload and is undone with the
move. Check the visible rows after applying the wrapper filter.

### Filtering an Outline across notebook layouts

Keep one OutlineFilter in the notebook window for the regular list and
Three View sidebar. Use the normalized OutlineHierarchy to find matches and
their ancestor paths. Expand the paths in the result traversal only. Passing
a card with a changed fold flag into the editor can save that temporary state.
Exercise a tagged child of a folded branch with an extended color, switch
between both outlines, and verify that clearing the filters restores the fold.

A SwiftUI List exposed a leaf's single button as the entire cell, while
the parent exposed a separate title and fold button. The regular Outline
and Three View use the same lazy stack and reserve the fold control width
even on leaves. Measure the 14-point difference between title buttons
and check a screenshot with the same parent and child on each platform.

### MindMap selection on blank paper

The floating toolbar and the selected card have different lifetimes. A tap on
blank paper must clear both the toolbar and the notebook's selection, including
in a linked notebook with no toolbar. Keep the gesture on the background so
pans and card taps still work. When selection becomes nil, avoid scrolling to
the first card used as a keyboard navigation fallback. Check the card's
accessibility selection trait as well as toolbar visibility after a paper tap.

For the pan and deselect test, choose paper beside the layer picker.
A percentage of the canvas can land on New Sibling after the action row
flips above the selected card in a short landscape split. Check the tap
against the current card and button frames after the pan.

## EPUB import and reading appearance

- Share the XML reading order, typography controls and CSS across platforms.
  Resolve each contents link relative to its navigation file. Decode path
  escapes once. A raw Unicode character mixed with %20 can cause another
  escape pass in URLComponents. Check the resolved file stays inside the book.
- On iOS print WebKit chapters into paginated PDFs. Test extracted text,
  outline destinations, local image pixels and a change in page count at
  larger type. Keep publisher JavaScript disabled. WebKit content filters
  rejected regex alternation on iOS 18.1. Use distinct file and data rules
  after blocking network loads.
- Preserve the original EPUB and active PDF independently. Store the layout
  with the PDF for transfers. Recheck marks and history inside the commit
  transaction before switching pagination. Offer a separate edition when
  page references could move. A Mac source_path sidecar triggers conversion
  on open, so avoid synthesizing one for restored mobile pagination.
  Revalidate the source edition and destination notebook after asynchronous
  rendering, including Save Copy. Roll back only files installed by that attempt.

- When printing rich text, use the same HTML export on both platforms. Copy
  image attachments into the chapter’s read-access directory. Propagate the
  chosen typography to the actual renderer as well as its cache key.
- On iOS, measure the document in the isolated WebKit content world, then
  size the web view to enclose the PDF capture rectangle. Verify the last
  paragraph after import and reflow. With Xcode 16.1, use an explicit
  completion handler for the content-world JavaScript overload to obtain
  the numeric height. [Apple’s capture bounds](https://developer.apple.com/documentation/webkit/wkpdfconfiguration/rect)
- Check bold and italic in a PDF using a named font such as Georgia. PDFKit
  can report a fallback font when extracting a system variable font. Keep
  the parent PDFDocument alive while inspecting its attributed page text.

### Shared document appearance

- Resolve the original format at the library boundary. An EPUB can have
  a PDF as its active file. Use the shared format badge and tab label
  for both platforms so the shelf and reader agree on the source type.
- Size the visible tab label separately from its touch target. Paint the
  selection across the whole tab, including the separate close control.
- On the iOS 18.1 simulator, a SwiftUI Menu can expose nested buttons
  that XCTest reports as unhittable even when tapping the visible menu
  works. For the tab menus, verify the measured bounds and touch size,
  tap the center relative to the app, then check the menu action's result.
  After closing the second book, use More → Documents on narrow screens.

### MindMap paper and pane controls

- Draw one viewport-sized grid behind the map header and canvas, including
  empty maps. Offset its origin by the measured header height. Observe the
  live scroll position in the paper view so panning does not rebuild cards.
  Keep hit testing on the Mac grid for canvas gestures and disable it on
  the mobile background, where the scroll view handles gestures.
- When swapping side-by-side panes, move document tools with their source.
  Keep the divider's touch regions adjacent along its axis, and commit
  the pane size only when the drag ends.

### Contextual PDF selection actions

- Anchor the shared action row to the visible PDF selection in viewport
  coordinates. Observe the PDF scroll view so scrolling and zoom keep the
  row attached. Only the visible strip should intercept touches. Flip the
  row at edges and dock it for a selection spanning the viewport.
- Clear a consumed native selection after applying a card command. A long
  press inside the previous selection can begin dragging the selected
  text. Verify both a Find result and a new finger selection, horizontal
  access to the swatches, and undo after changing a title or creating a card.

### Resizing a PDF passage on touchscreens

- Put the two touch targets in the PDF viewport and convert between page
  and view coordinates. Account for the distance from the initial touch
  to the text edge so grabbing a knob does not move the boundary.
- Track the selected segment by its stored ID. Draw the live selection in
  a temporary layer during the pan. Resolve the final text on release and
  save the segment, aggregate geometry and emphasis together in one undo
  operation. Preserve separate custom excerpt text and unrelated card edits.

### Legacy PDF selection endpoints

- Imported cards can have two PDFKit page points and no stored rectangles.
  Use the shared Mac selection resolver for those cards. Prefer explicit
  segment or highlight rectangles. Keep page-only notes as page jumps.
- When appending a passage, materialize the old coordinates on the draft
  before replacing its endpoints. Check a selection that starts on a later
  page and ends on an earlier one, and reject an unresolved original anchor.

### PDF passage emphasis on mobile

- In a tall iPad split pane two pages can fit at once. A PDFKit search
  jump may leave the native current page unchanged. Use the match’s page
  for the reader counter and its page-card list.
- Match the selected PDF text against a card’s document and per-line passage
  bounds. The same words may appear elsewhere on a page or in another card.
  When applying emphasis, let the reader choose the owner before changing it.
  A normal tap on a saved highlight instead cycles through matching cards
  and passages in notebook order. Reuse the active passage for a secondary
  click. Test a repeated line, overlapping segments, and wraparound.
  At the top of a portrait phone, PDFKit can display its edit menu over
  the same words and receive the second tap. Give a saved note priority
  over competing single taps. Check a stationary hold, a double tap
  to zoom and separate taps through a full cycle.
- Some imports store emphasis phrases without rectangles. Resolve them within
  the card’s bounds before the first geometry edit. Preserve unrelated marks
  and compare the current emphasis before applying undo. Draw and hit-test the
  dotted baseline at the same page coordinate on both platforms.

### MindMap card proportions

- Resolve emphasis against the displayed excerpt after shortening link
  markup. Measure the heavy runs when reserving map space. Keep linked runs'
  destinations and solid underlines when an emphasis phrase crosses a link.
- Inline references open an independent map. Resolve aliases against the
  library and expand the target’s ancestors in preview state. Only “Open in
  Main MindMap” changes the reader. Exercise taps on the actual text label,
  then close the preview and check the original selection and folds.

- Keep layout clearance outside the painted card. A centered, line-limited
  preview in the entire tree frame produces a thick colored margin that
  grows with the amount of hidden text. Draw the title strip and cream body
  at their intrinsic heights. Use the shared surface, text sizes and insets.
- Measure mobile text using UIKit with the same line spacing as the view.
  Character counts miss word wrapping and wide glyphs. When a crop replaces
  OCR on the map, reserve only the image slot. Check rendered heights for
  title-only, untitled, mixed-script and annotated cards.
- On a physical iPhone running iOS 26, a map with one card can expose that
  card as a button covering the entire drop canvas. Group the canvas
  children in an explicit accessibility container and hide the clear
  deselection background from accessibility. At 100% zoom, check the
  button width against the 220-point card and tap it to open its actions.

### Keep the New Note insertion point above the keyboard

New Note uses the shared scrollable sheet instead of the Edit Card form.
Attach the writing viewport to its scrolling content so it can reveal the
active title, comments or tag without scrolling the fixed header. On a
landscape iPhone, Save could succeed while every character of the title
was under the software keyboard. Check the typed line between the header
and the keyboard before saving. Verify the saved note separately.

### Restore a new freeform note after the keyboard closes

Keep a note's tap position pending through the map's resize passes.
On iPhone the sheet dismissed with the viewport back at 715 points
while the scroll view was still 413 points high. A deferred scroll to
the old origin overwrote the placement, leaving the card above the
visible pane. Let the saved location take precedence over that origin
and wait for the scroll view to adopt the new height before placing it.

Test on empty paper at 120% zoom and after panning a populated map.
Check both coordinates after Save and Redo. Exercise a software keyboard
as well as hardware input. Running the card editor keyboard actions
before the paper tests reproduced the software keyboard transition on
the simulators when a single test after boot used hardware input.

### Creating a note on MindMap paper

- Recognize the double tap on the background of the scaled scroll content.
  A local touch already includes the scroll offset. Divide by zoom once and
  subtract the freeform layout inset before saving the canvas position.
  Exercise this with a negative-position root and a scroll to a distant card.
- Keep an empty map interactive. The empty-state overlay should pass taps
  through. Save the note and its child-map membership in one transaction.
  Record the stored note for undo and check for subsequent edits, references,
  review data and children before removing it.

### Moving MindMap cards on touchscreens

- Apply the freeform drag gesture to the painted card and lift that same
  surface for tree drags. A replacement label can lose the scan, notes,
  tags and intrinsic height. Keep position controls outside the card.
- Keep the translation in canvas points and write the position on drop.
  A separate drawing layer for incident edges can follow the moving card
  without remeasuring the tree or redrawing the resting connectors.
- Check a tagged excerpt before and after entering Move cards at a
  non-default zoom. Verify the drag distance and that resetting one of
  two positioned cards preserves the other card's position.
- On iOS 18.1 a short horizontal move could be lost while the card also
  handled taps. Offset the drawing inside a fixed rectangular hit target
  and give the drag precedence there during arrangement. Verify both
  tapping to select and dragging a second card.
  [SwiftUI gesture composition](https://developer.apple.com/documentation/swiftui/composing-swiftui-gestures)

- For inline title editing on iOS, give the colored header an exclusive double-tap and single-tap gesture. Keep the card’s normal activation and VoiceOver actions on the reading surface, and remove drag and selection gestures from the focused field. Treat an empty stored title as editable even when accessibility uses the excerpt as the card’s name. Undo a rename against the stored title so subsequent comment or position changes survive.

- Check the selected card with the floating toolbar closed, especially
  after saving a media excerpt. Sibling, child and deck must remain
  available alongside comment, link and style. At 100% zoom the 220 pt
  card fits six 32 × 44 pt targets after two 8 pt insets and a 12 pt
  corner. Use the same minimum widths as the zoom controls (28 pt or
  44 pt for accessibility). When they no longer fit, move the whole row
  below the map with 44 pt targets and allow horizontal scrolling.

- Size the MindMap action row in canvas coordinates. On mobile, divide the minimum touch target by the committed zoom and include the resulting row height in tree and freeform packing. Switch to pane controls when a scaled card cannot fit the buttons. Keep the inline title editor outside the selected card’s button group so showing or hiding that group preserves keyboard focus.

- On a landscape iPad mini, the software keyboard can reduce a split reader's map to a few dozen points. While editing a title, measure the entire map pane before deciding whether to hide its zoom controls, then center the header if the full card exceeds the visible height. Measuring the scroll viewport for the hide decision can make the controls repeatedly disappear and reappear.

### Importing saved web pages on iOS

- Stage a standalone HTML document in an isolated directory before rendering.
  A Safari Web Archive can store an image under its original HTTPS address.
  Filtering every network URL in the native archive view can hide that image
  even when the bytes are present. Serve archived resources from an in-memory
  scheme handler, retaining their relative paths and disabling publisher scripts.
- Check the actual printed pixels using an image shown by an archived stylesheet.
  Verify the last searchable line, content height after reflow, and the original
  suffix and bytes after a library transfer. A successful PDF write alone can
  leave a reader with missing illustrations.

### Editing native RTF note tables on mobile

- An iOS TextKit 1 text view can lay out and serialize imported Mac table
  paragraphs through the public RTF APIs. Check the emitted cell and row
  controls before editing. Keep the original bytes on an unchanged draft.
  Use standard text scaling when reading and writing a table. Check the
  saved RTF with AppKit for cell coordinates, borders and font sizes.
- Keep the default UIKit editor for ordinary rich text. Switching those
  drafts to TextKit 1 can change font substitution for an emoji inside a
  mixed bold and italic selection.
- Apply a short preview's height limit after laying out the complete table.
  Setting maximumNumberOfLines on the TextKit 1 container inside a row can
  repeatedly invalidate the same glyph range and stall the outline on iOS
  18.1. Exercise a table from the outline as well as the full editor.

### Importing Word documents on mobile

- Resolve the main document from the package relationships and embedded
  pictures from the main part's relationships. A part can have a different
  filename or live outside the conventional word folder. Resolve encoded
  paths relative to the owning part and keep them within the unpacked DOCX.
- On a continuous PDF page, measure the rendered heading elements after
  WebKit lays out the document. A page number alone loses the destination
  and a text search can match an earlier mention of the same heading.
- Compare an actual Word package across Mac and mobile. Apple's desktop
  textutil HTML export omitted the numbered markers and inline illustration
  in the survey fixture. Test the printed pixels and the list text as well
  as the PDF width, chapter position and original bytes after transfer.
- A Word chapter heading can move between WebKit layout and PDF capture
  on iPad. Match the whole heading line against the printed PDF when
  available, and retain the DOM position for repeated titles or wrapped text.

### Mobile notebook pane toolbars and PDF page breaks

- Keep notebook history on the study toolbar. When the document fills the
  window, put the same Back, Undo and Redo actions there. Use a single
  history stack and expose its next operation as each button’s VoiceOver value.
- Measure the pane for toolbar fitting and the whole notebook for popup
  placement. A menu anchored in a trailing or lower pane still needs to fit
  the notebook after a divider drag or rotation. Keep the divider’s visible
  separator independent of the resize grip’s 44-point touch target.
  Size the touch region explicitly at the pane boundary. Clipping alone
  allows touches outside the drawing area. [SwiftUI hit-testing example](https://gist.github.com/ole/7dfad1b91a0bf7185c6ad6ff37ab8c1b)
- PDFKit page spacing, page shadows and the backdrop are separate settings.
  Disable `pageShadowsEnabled` before attaching the first document and
  reuse the shared separator settings when changing display mode. Clearing
  shadows from existing sublayers during layout lets newly visible pages
  draw a shadow first and then animate it away. Keep the page backdrop
  light gray in both appearances, since the gap exposes this color.
  Check the distance between converted page bounds and inspect a screenshot
  between pages as well as verifying the PDFView properties.

- In a three-pane notebook, subtract the outline and its separator before
  dividing the remaining space between the map and PDF. Keep the requested
  view mode and outline filter when a narrower window hides the sidebar.
  Verify a round trip through portrait and landscape with a live search.
  Remove an unavailable sidebar from the view hierarchy. A zero-width
  frame can leave its text field in the iOS accessibility tree. Own its
  search and color filter at notebook level so either layout can restore it.

- A PDFKit reader can hide a printed footer while its native text selection
  still contains the underlying glyphs. Use the shared page-number filter
  on selections before copying, finding, excerpting or resizing a highlight.
  Track the mask in page coordinates through scroll and zoom. Verify both
  the rendered footer and selectable text after a native package round trip.

- For an in-page rectangle excerpt, bind the drag to its starting PDFPage
  and clip the region to that page's crop box. Keep the original rectangle
  for navigation and hit testing. Use the shared line resolver to paint
  multiline highlights. Render the selected region after release and test
  its pixels and annotation alignment at each quarter-turn with a nonzero
  crop origin.

### PDF action strips in the touch reader

A saved card and PDFKit’s native text selection can refer to different
passages. Track the tapped card and segment separately. Give a fresh text
selection priority, and anchor the saved controls to visible rectangles in the
current document. Place the strip above the rectangle-capture overlay so
another crop can start outside the strip while its buttons remain reachable.
Keep its horizontal scroll position when recoloring the same passage.

For dotted emphasis, retain the exact line the reader tapped as well as the
full phrase’s rectangles. Anchor Research and Delete to the tapped line,
even for a phrase that spans pages. Render the transient blue selection in
the viewport overlay so it follows zoom and never enters the exported PDF.
Resolve overlapping marks before offering deletion.

### PDF page navigation

Keep the page badge and jump field in the PDF overlay so presenting or
dismissing the controls does not change the PDF viewport. A page change
notification misses scrolling within a single page. Observe the current
document scroll view's pan gesture too, and send a throttled signal to the
badge. Keep manual scroll position distinct from explicit page visits:
record the origin before asking PDFKit to follow a link, find result or
jump, and restore each document's history when switching tabs. Test the
document menu in its scrolling and unscrolled layouts.

Tie delayed badge dismissal to the visible overlay with SwiftUI's
[`task(id:)`](https://developer.apple.com/documentation/swiftui/view/task(id:priority:_:)).
Remove the hidden button from the accessibility tree when the delay
expires, and keep it available while it has accessibility focus.

### PDF Find results

Deliver PDFKit result counts after the Mac representable finishes
`updateNSView`. A synchronous SwiftUI state write during that update
left the Find bar showing “No matches” even while the PDF highlighted a
real result. Key cached results by document and query. Verify both the
selected passage and the counter when stepping past either end.

On iOS, debounce typing and finish receiving the cancelled PDFKit search
before starting another one on the same document. Scope match events to
the open PDF, filter hidden footers, and keep an explicit viewport highlight
while the Find field has keyboard focus. Test changing a query during the
first search, closing the bar, and using the result as an excerpt.

### Bookmark panels in split notebooks

Resolve the bookmark arrow and the document pane from the same layout
pass. Clamp the bubble to that pane after swapping sides or rotating the
device. Keep the dismissal area across the notebook. When the document
is hidden, anchor the list to Notebook Settings and reveal the PDF on a
page jump. Keep the toolbar icon and the list on the same saved-page
state; delete all bookmarks with a document-scoped database statement.

Use the automatic button style on native list swipe actions, even when
the tap buttons in each row use the plain style. On iOS 18.1 the inherited
plain style hid the swipe action. Exercise a partial swipe and the visible
Delete button as well as the row’s independent trash button.
[SwiftUI swipe-action button styles](https://www.neilmacy.co.uk/blog/swiftui-swipeactions-buttonstyle/)

### Restoring a PDF at the top of a later page on iOS

A zero offset on a later page is a real reading position. On iPhone,
PDFKit accepted a page jump before the host had bounds, then displayed
page 1 on first layout. Queue the crop-box top through the same deferred
destination used for a partial page. Clear it on explicit navigation.
Check the visible PDF content as well as the page counter after layout.

### Opening a long list of PDF bookmarks

Scroll to a valid page identifier after SwiftUI lays out the list. When
the current page has no bookmark, reveal the closest saved page and
keep the selection empty. Break ties toward the earlier page. Key the
scroll task to the current page and its bookmark state so deleting an
unrelated entry leaves the reader's manual scroll alone. Test a list
longer than the panel on both platforms, including adding the current
page after scrolling away and removing the bookmark after a jump.

### Keep the split grip clear of PDF Find

On a landscape iPhone the keyboard can leave just 173 points for both
panes. The divider's invisible collapse target covered the center of
Close PDF Find when the document was on the left. Resolve the bottom
of the actual document tabs in the overlay, including any extra Find
row. Move both the grip and edge restore control below that boundary.
Keep the separator and pane widths when the full 44-point grip cannot
fit. Tap the X by screen coordinate while typing and verify both panes
are still visible when the keyboard leaves.

### PDF search across document tabs

The Mac keeps the query and match number when switching PDF tabs,
clamping to the last available result in the new file. On iOS cancel
the previous search, discard selections and subscriptions tied to
the outgoing PDFDocument, then search the incoming document. Keep
explicit page and card destinations independent from a tab switch.

PDFKit can move to a distant match, chapter or card within the same
page without sending a page change. Signal reader activity after each
jump so the position saver runs even without a drag. Check a tall page
after closing Find and switching tabs. Compare the actual passage's
screen position, since both the old and new positions show page 1.

### PDF outline navigation on continuous ebook pages

Two outline headings can share a printed page and have different destination
points. Keep each node's outline path, including groups without a destination.
Resolve the selected node's PDF destination or GoTo action against the open
document. The page-only callback on Mac discarded that destination before
the reader received it. Pass the entire section to the reader and record the
departure in history. On both platforms convert the reading edge to the
active page's coordinates when reopening contents. The AppKit view can be
unflipped, so its origin alone does not identify the top. Exercise two
headings on the same page and check the selected row after Back and Forward.
Compute section note counts once per outline update
and scope the cards to the open document and notebook.

The selected heading can be below the visible rows or inside a closed
group. Expand the path by ID, including parents without destinations, and
scroll after the lazy stack has the new row IDs. A search temporarily
reveals matching descendants. On clearing it, restore the user's disclosure
choices and scroll to the selected row or its outermost closed parent.
Trigger this on opening and clearing search so a manual collapse does not
move the list. Check visibility inside the panel, since a clipped row can
still be present in the accessibility tree.

### Live typography previews in the document pane

A reflow preview owns a temporary PDF. Display it over the reader so
cancelling a change leaves the live PDF, reading history, and annotations
intact. Capture the page fraction and within-page offset before rendering.
Install the exact preview the reader approved. In-place editions need a
document-ID-prefixed revision filename that Document.ownsPDF accepts.
Otherwise Library.source falls back to the old original filename. Test
that the installed PDF bytes match the preview and that the open document
survives a cancelled preview and a protected-edition save.

### Managing documents in the mobile notebook

The Mac tab bar opens the same manager in two modes. Keep **+** on the
searchable list of existing library books and **Manage** on the attached
list. Present Files after the manager finishes dismissing. A notebook can
retain its cards after its last source is detached, so keep the manager
reachable from notebook settings when the tab bar disappears.

Measure the list content before fitting a sheet. An iPad can report the
new window orientation while the sheet’s controls still have their old
coordinates. Rotation tests should wait for the sheet header to recenter
and use a full-screen capture to check the result.

### Audio and video excerpt cards

Measure the transport, clock, speed choices and excerpt action inside
the document pane. Keep one set of buttons mounted during split changes.
The iOS transport targets already include space around the icons. Adding
the Mac gaps between them can force an extra row on an iPad mini.
Exercise the longer Finish Excerpt state as well as the idle row.

In landscape on iPhone the fixed 140 pt audio disc and caption pushed
the speed controls below the window. Reserve the timeline's height
before sizing the artwork. Verify the last speed is hittable with the
pane narrow and confirm the mark and speed survive expansion.

Capture the playhead at the tap and clamp the end to the actual media
duration. The Mac and mobile card should carry the same source hash,
time range and map placement. On iOS, observe AVPlayerItem.duration for
the open item before enabling capture. Set forwardPlaybackEndTime when
playing the card and clear it after playback ends so the full recording
can play again. Test the early stop on an actual local media file.

Audio excerpts can have neither text nor an image. Their saved timestamp
is sufficient content for the editor. Keep text recognition available
for a video poster and keep PDF page navigation off timestamp cards.

Keep the media timeline’s playhead observation inside the playback pane.
Owners can replace an AVPlayer while reopening the same document. Scope
its observer to the player instance and remove it from that same player.
Generate filmstrip frames in a cancellable task keyed by source and
loaded duration. Scrubs and five-second skips clear the saved passage’s
end boundary so playback can move beyond the excerpt.

In an iPhone landscape split, the system media title menu began at
x=334 while its document pane started at x=427. Anchor the switcher to
the media title in document coordinates. Measure the full wrapped rows
inside the scroll view and limit the viewport to the available height.
Check both the first and last row against the visible panel. A short list
must hug its contents, and a long list must scroll to the final volume
and Manage Documents. Reselecting the active tab keeps the same player
and unfinished mark.

A media excerpt can be selected while its floating toolbar is closed.
Saving it on Mac shows the card row, while tapping a saved timeline range
also opens the toolbar. On iOS, use the same row owner for layout, inline
actions and the detached row at small zoom. Clear it on a blank-paper tap
even when the toolbar is already closed. Request map focus on every range
tap so replay can return to the same card after a pan. Temporarily reveal
folded ancestors without changing their saved fold state.

In the iOS notebook, the first tap on SwiftUI VideoPlayer exposed its
own scrubber and ten-second skips over the shared five-second transport.
Use an aspect-fit AVPlayerLayer with one accessible button for the whole
picture, including letterboxing. Route it through the timeline toggle.
Keep native controls in a separate full-screen presentation with the same
player. Disable the covered notebook and keep the mark outside the video
surface. Check the paused frame after rotation and dismissal.
[XCTest can list covered controls](https://developer.apple.com/documentation/xcuiautomation/xcuielement/exists).
Check that background actions are disabled or hidden and cannot receive
taps while the cover is visible.

The final translation of a drag can be zero even after a long scrub.
Give the drag priority over a separate spatial tap so only a tap replays
a saved passage. Pause once when dragging starts, clear the excerpt end
and ignore periodic time updates until release or cancellation. A queued
tick can predate the final seek, so read the current player position on
delivery. Keep the five-second buttons independent of drag-to-pause.
Test an active saved passage by dragging within it, checking the clock
stays put and then tapping the same segment to restart playback.

On a cold iOS media open, AVPlayer can report a requested rate of 1
while the item is still preparing and the playhead is at the seek target.
Wait for readyToPlay and a successful precise seek before setting the
excerpt boundary and playing. Cancel pending starts when the reader pauses,
the user scrubs, or a different card or player takes over. Test actual
playhead progress and the stop time, including rapid card changes.
Filter the initial unknown status in Combine before bridging to async.
Otherwise a fast ready notification can arrive between iterator requests,
leaving the task waiting even though the item is already ready.

### Review shelf and notebook-backed decks

Open the shared Review browser on Custom so notebook study sets do
not look like decks the user created. Include empty and tag-based decks
there. Keep notebook counts in the shelf snapshot so All, Notebooks and
Due still work. Preserve the selected filter during a review session
and when refreshing counts.

A custom deck can share its UUID with the notebook from which it was
created. Keep deck memberships and notebook study groups in separate
namespaces when counting or starting reviews. Show the custom deck
once on the shelf and use its own eligible cards. Keep empty decks
accessible for adding cards through deck management.

A shelf cover starts a review. Its separate action opens deck management
or the source notebook. Keep membership, review history and sorting
intact when the reader refreshes the library after opening a member.

### Flashcard review sessions

Deck covers and notebooks present the same fitted review sheet. Refresh
shelf counts on dismissal while preserving its search, sort and filter.
Deck management and the study schedule can also push a review screen. Attach dismissal to the session itself so Close
and Done return to the correct caller in both paths. Keep the no-due
state distinct from a completed grading session, where undo still
applies. Share card typography and completion metrics across platforms
while leaving queue changes and scheduling with the active session.

### Opening a source from review

Previewing a source keeps the review queue alive. Jumping to a source
dismisses review and selects its card in the editable notebook. Route
shelf and schedule jumps within the originating window and library.
Reuse an open notebook when review began there so its navigation state
survives. For PDFs, wait until PDFKit has laid out the destination before
anchoring saved highlight actions, especially when revealing a hidden pane.

### Floating mind map controls

Anchor zoom and overview controls to the visible map viewport. Keep the
card action fallback and arrangement hint outside that viewport. Size
the visual zoom capsule independently from its touch targets. When
both corners cannot fit side by side, lift the overview by the measured
controls height so it stays clear as the pane resizes.
A scroll view at the bottom safe-area boundary can expand its native
bounds under the home indicator. Leave one display pixel between the
map and that boundary so scroll anchors, touch locations and visible
controls all use the same viewport.

### Choosing a map layer

Anchor the layer list to the map pane so an open document stays visible.
Give the list a bounded scrolling fallback for long notebooks. Keep
editing in the notebook's sheet presenter so replacing a canvas on a
layer switch cannot dismiss an unsaved draft. Specify a rectangular
hit shape inside each plain icon button's 44-point label, including
the return arrow. Fit an explicitly chosen layer after its new viewport
has a size. Use the shared canvas fit for this navigation and preserve
the separate mobile Fit map action for viewing all cards at once.

### MindMap reference arrows

Draw reference paths and arrowheads from the same routed geometry on Mac
and mobile. A route can bend exactly on a card edge. Carry the clearance
across that bend to keep the head visible on the exposed path. Use both
endpoints for a two-way reference and retain its direction when the note
text also links the cards. Keep dash lengths in screen points during zoom.
During a freeform drag, resolve the moving frame on demand and reuse the
stationary paths. Include the full set of peer links when computing lanes.

### MindMap hierarchy branches on touch screens

Build paths from the visible cards’ normalized parents and current fold
state. Determine which cards have children before pruning descendants.
Otherwise a collapsed parent disappears from the set of parents and loses
its stem. Use the parent’s accent and compensate stroke width for zoom.
For pinned layouts, check neighboring frames against the fold button’s
touch target. Use the Mac stem endpoint whenever there is room.

### Creating a branch from the MindMap

Derive the new card from its stored source before the map refreshes.
Share the Mac insertion logic for tree order, paper coordinates, color
and document position. Open the inline editor using the new card’s ID.
When undoing creation in a child map, check membership through the parent
chain. Only top-level members necessarily appear in the anchor’s links.
Compare floating controls with the actual title field in screen coordinates.
A split map can meet the usual minimum height while a software keyboard
still places a short card underneath the zoom bar.

Keep the newly created note selected through inline editing. Group its
title and optional action row in a stable stack so a keyboard resize
cannot replace the first responder. Use the whole pane height to hide
controls in a short split, and keep the floating toolbar clear of the
measured editor as its title wraps. When a row or toolbar action starts
another note, finish the active field in the same window first. Deferring
that save until disappearance can put the previous rename after the new
creation in undo history. Exercise typing a child title, tapping the
sibling shortcut without Done, and undoing both sibling changes.

### Hardware keyboard focus in the mobile MindMap

Register map shortcuts in the selected pane’s window and release them on
touches outside the pane or when a text field takes focus. Use the visible
map frames for arrow navigation and reveal the source without invoking the
selected card’s tap-to-edit action. When a shortcut creates a branch, focus
its native title field after it joins the window and save its current text.
Exercise two consecutive branches and type a space inside the title.
On the iOS 18.1 simulators, XCTest can omit the Command modifier or the
arrow event. Verify those inputs through Simulator and test UIKit command
dispatch and text-field focus separately.

For printable Command shortcuts, send a standalone Command key through
XCTest before the first chord. On the iOS 18.1 simulator the first
printable event can arrive without its requested modifier. Exercise two
consecutive zoom steps in each direction. SwiftUI can retain the action
from shortcut registration, so read the current zoom binding and viewport
inside the action to keep each step centered at the current scale.

### Reserve the layer picker when positioning an inline title

On a landscape sixth-generation iPad mini with the software keyboard
open, about 190 points remained above the keyboard accessory. This is
just above the threshold for keeping the layer picker visible. Centering
a 126-point card put its top only 32 points below the pane edge, inside
the picker’s 44-point touch area. The same split could pass in portrait
and on a simulator with a different keyboard.

Clamp the title's scroll target using the visible height, actual zoom
and reserved picker area. Keep the midpoint on a roomy canvas and focus
the header of an oversized card. Do not move the whole map based on the
changing draft height. Exercise child and sibling creation in both
orientations with a software keyboard and compare their title frames
to the visible controls.

### Center the inline title after the keyboard resizes the map

On a landscape iPhone the keyboard and its accessory bar left about
86 points of paper. SwiftUI received the new viewport before the
underlying scroll view resized. Centering immediately put the title at
y = 144, below the visible bottom at y = 130. Wait for the scroll view
to adopt the pane height before resolving the title anchor, including
when closing the keyboard. Keep the wait cancellable on further resizes.

Exercise an empty title with the software keyboard in both orientations.
Check the field against the visible canvas and the top of the keyboard
accessory, type into it, save, undo, redo and cancel a second edit.

### Keep mobile UI tests independent across rotations

A failed assertion with continueAfterFailure disabled can bypass the
test's deferred orientation reset. A failed landscape Find test left
the rest of a full phone run in landscape. Restore the starting
orientation in XCTest teardown as well. Explicitly choose the starting
orientation for tests that depend on a transition.

The landscape form can extend under the sensor housing. Scroll the
gutter just outside a visible cell instead of the screen edge. Scroll
long notebook menus inside their measured bounds before tapping a row.
Wait for the rename field to appear and disappear around Cancel.

With the landscape keyboard open, XCTest can request an impossible
scroll-to-visible on a focused field or report visible controls as
unhittable. Type into the focused Find field, tap the measured button
centers and verify the resulting match count, tab and passage. Check
MindMap search centering against the visible card and dock together,
excluding the layout's connector and tag allowances.

### Keep manual MindMap zoom during a pane resize

Collapsing the document can schedule a fresh opening fit while the map
waits for its scroll view to resize. Reset Zoom can take effect before
that task resumes. Invalidate the opening fit when a button, shortcut,
pinch or modified wheel gesture takes control. Recheck the fit after
the wait so an old resize cannot undo the new scale.

On a sparse map, reset from 60% to 100% immediately after collapsing
the document. Check the card width and zoom before pointer scrolling,
after scrolling and on restoring the split. To isolate timing, temporarily
slow the resize in the test fixture and confirm the reset falls inside
the wait. Remove the delay before running the normal suite.

### Pointer scrolling on the mobile MindMap

Use a scroll-only pan recognizer on the map’s own scroll view. Read the
modifier when the gesture starts and keep finger input on its native path.
Measure the paper point and pointer in UIKit coordinates, then restore the
same point after the new layout. SwiftUI’s viewport estimate drifted on a
single wheel tick. Test a full tick delivered in one frame as well as
successive trackpad updates. Xcode 16.1 sent an unmodified iPad scroll
even inside `perform(withKeyModifiers: .command)`. Check actual pointer
panning separately from the flagged event and anchor in a hosted map.
On the Mini running iPadOS 26.5.2, the Xcode 16.1 runner also sent a
wheel event that left a plain UIKit scroll view at its starting offset.
A touch drag moved the same view. Run the native wheel regression on
the iPad simulator and verify the combined gesture with accessories.

[Apple’s pointer input guidance](https://developer.apple.com/videos/play/wwdc2020/10094/)

### Blank MindMap paper menus on iOS

Keep empty paper clear like the Mac canvas. The same notebook can open a
PDF, a recording, or no source at all, so PDF-only instructions do not
belong over the paper. Expose the empty state and New Note through the
canvas accessibility interface. The standalone Outline has no paper
gesture, so its New card action should reuse the reader's draft creation
and capture the current time for media.

On iOS 18.1 an action inside ContentUnavailableView stayed in the
accessibility tree even with accessibilityHidden applied to the button
and its parent. Remove the covered action while the menu is open. Check
that exactly one New card button is exposed in an empty notebook.

Keep the New Note menu in the map viewport with the floating controls.
A dismissible overlay outside the ScrollViewReader left the outer
hosting view intercepting the next press even after its button vanished
from accessibility. Limit hit testing to the visible menu and check a
second press after dismissal. Store the press in canvas coordinates and
pass its viewport location through the same placement path as double-tap.
After panning and zooming, verify the saved note against a pinned card.

### Card context menus and branch dragging on iOS

Attaching a SwiftUI context menu to a tree card intercepted its drag even
when the drag modifier was outermost. Observe the stationary release with
a simultaneous UIKit long press on the map scroll view. Measure movement
in window points and route the action by the pressed card ID. Give the
secondary-button recognizer priority over competing card gestures. Keep
the menu inside the map viewport and allow its rows to scroll when space
is tight. Test a stationary hold, an actual reorder and reparent, and an
iPad secondary-click after dismissing and reopening the menu.

[Apple’s drag lift and simultaneous recognition documentation](https://developer.apple.com/documentation/uikit/uidraginteraction/allowssimultaneousrecognitionduringlift)

### Card editor layout and keyboard access

Keep presentation size separate from the editor’s identity. On iPadOS 18
the fitted sheet can use the Mac dimensions, while a compact window uses
the system proposal. Rotate with an unsaved tag and verify the draft
before saving. Give the title a multiline editing surface that fills its
visible box. A padded single-line control left most of the box outside
the text input’s hit area. Exercise the lower organization rows after
typing, and reopen the image card from a filtered outline to check the
preview remains stable at the new sheet size.

### Inline RTF comments on iPad

Keep the attributed text view alive for the card draft, including while
the form scrolls and the device rotates. Mirror its plain text for card
validation and text links. Serialize the rich content when saving or
handing the draft to the expanded formatter. Cancel in the formatter
returns to the inline edits, while Cancel on the card discards both.
Use the same TextKit table decoder and read-only fallback in both views.
Exercise these boundaries by editing an actual table cell and reopening
the card to check the surrounding cells.

### Card editor keyboard shortcuts and nested sheets

On iPad with the hardware keyboard bar showing, a long press in a
focused, empty title can leave just the caret and no Paste menu. For
copy checks, attach the simulated keyboard and send Command-V into the
focused title. Compare the resulting text with the expected value.

Keep one registration for the two editor shortcuts. The card owns the
optional formatting draft, and both toolbars dispatch to the active
draft. On iPad, registering Return on both sheets could save the card
prematurely or leave Save unresponsive after Apply. Verify consecutive
Return presses across dismissal, and cancel each sheet with unsaved
changes. A focused multiline field needs Return for a paragraph and the
tag field uses it to add a tag.

On the iOS 18.1 simulator, XCTest’s named Return and literal carriage
return did not submit the sheet. A literal line feed sent through
`typeKey` exercised the same Save action as pressing Return directly
in Simulator. Reopen the card and check its persisted color as well.

[Apple’s default keyboard action](https://developer.apple.com/documentation/swiftui/keyboardshortcut/defaultaction)

### Keep the active mobile card field above the keyboard

In a fitted landscape iPad sheet, the form can extend behind the docked
keyboard even after UIKit lifts the sheet. Measure the field, form
viewport, and keyboard in the same window coordinate space after the
keyboard moves. Scroll by the missing distance. A short field can fit
in full. For an inline table taller than the available space, follow
the UITextInput caret so the active cell stays readable across rotation.
In UI tests, check the field against the navigation bar and keyboard
accessory as well as the keyboard itself.

[Apple’s keyboard layout guide](https://developer.apple.com/documentation/uikit/adjusting-your-layout-with-keyboard-layout-guide)

### Restore the main MindMap in shared database coordinates

The Mac saves the on-screen position of canvas coordinate (0, 0) and the
zoom. The mobile freeform layout shifts negative card coordinates onto
scrollable paper. Add that shift times the zoom when saving the paper
origin and subtract it when restoring. Look up the document first, then
the notebook. Flush both records together when leaving the document and
ignore later scroll callbacks from its old canvas. Check reopening with
an off-center card at a non-default zoom. A card link takes precedence
over the saved position, including when the link opens another document.

### Keep panned paper in place through mobile pane resizing

The Mac preserves the screen position of the canvas origin across a
divider drag. Mobile scroll content has half a viewport of margin on
each edge. Capture the visible upper-left canvas point before updating
these margins, then scroll back to that point once the new geometry is
in place. An active inline title still needs to follow the keyboard.
Measure an off-center card across divider drags and both rotations at
non-default zoom. In landscape the iPhone scroll accessibility frame
extends under the sensor housing. Measure horizontal offsets from the
visible study toolbar after the rotation animation finishes.

Two cases need different resize targets. Refitting an untouched opening
view keeps the first card visible when the document pane opens. Check
both the previous zoom and the center in screen points before doing so.
When Fit moves the selected row below the map, the viewport gets shorter
in the same update as zoom. Carry the requested fit center through that
resize. Restoring the previous origin with the new scale can move an
entire parent branch offscreen. Check both parent and child immediately
after Fit and after dismissing the controls.

### Verify touch targets after swapping unequal notebook panes

On iOS 18.1, swapping unequal notebook panes could move the PDF toolbar
visually while its Find button still reported its old screen position.
Disabling touches on the closed settings overlay alone did not restore
the button. Refresh the toolbar and divider identities on the explicit
swap action. Keep the PDF and the canvas mounted, including during a
resize or rotation. Exercise both side-by-side and stacked panes by tapping
Find at its visible center, checking the search field, then dismissing it.

### Restore within-page PDF positions on mobile

A page-change notification misses scrolling within one page. Sample the
top edge in crop-box points after scroll activity, let momentum settle,
and flush before changing documents or leaving the reader. The page
at that edge can differ from PDFKit’s current page. An offset on page
zero is also a saved position when reimporting a document. Defer the
initial destination until PDFKit has a viewport, and clear it on a
card or page jump. Verify reopening with a text line’s screen position
as well as the page number.

### Keep the top visible PDF page through a pane resize

In continuous mode, PDFKit can report the second page as current while
the end of the first page is still visible. Use the same top-edge page
for resizing and saving, then restore the visible corner in page space.
If a tall pane showed nearly two pages and rotation puts the previously
current page entirely below the viewport, bring that page back into view.
Test with a partial page above the break and with a page jump before
rotation. For fit-to-width checks, measure the distance from the tab
strip to a heading in units of its rendered height as the scale changes.

### Restore PDF tabs from one document's page and offset

SwiftUI can reuse the Mac PDF reader when the tab changes. Its page
binding still refers to the outgoing PDF. Restore the incoming document
from its saved page and offset together. Keep the badge independent of
that pair, detach page notifications during the swap, and finish any
pending scroll save with the old document's callback. Measure the exact
viewport edge on both platforms. Sampling five points inside the view
adds drift when the destination is restored at the edge.

Exercise short and tall PDFs in the same host. At a page break the
center can lie on the next page. Check the page and offset at the top
and compare the heading position over repeated tab switches.

### Preserve the active page when returning to a continuous PDF tab

After Reading Appearance → Save Copy on a phone, the original tab can
return to exactly the same text while its badge and bookmark target move
back one page. The saved top edge may still show the end of that page.
On the Mini running iPadOS 26.5.2, PDFKit’s currentPage still reported
page one after restoring the exact offset while the center of the pane
was on page two. Use page(for:nearest:) at the viewport center once the
requested point reaches the top. If a tall pane clamps the scroll, keep
the requested page so shrinking restores its offset.
During first layout, defer publication of the active page and discard
it if the user has already scrolled, navigated or switched documents.
Test a fresh open and repeated switches between two imported PDFs. A new
Document with the first file’s path has no PDF under its own ID.

### Keep Single Page navigation when switching mobile tabs

Continuous Scroll can save the end of the previous page above the
selected page. Moving to Single Page can leave the page indicator
unchanged, so PDFKit need not send a page-change event. When leaving
a single-page PDF, save the displayed page even without a pending
scroll, and clear the previous continuous offset. Verify switching
back through the all-documents list before scrolling again.

### Use the reader's full height on iPhone and iPad

Hiding the toolbar alone leaves strips above and below the PDF when the
workspace still respects the vertical container insets. Extend the workspace
itself to both edges for immersive reading. When phone tools are visible,
respect the top cutout and extend their background behind the status bar.
Keep the keyboard and landscape side insets. Check the pane's top and
bottom against the window on both devices. PDFKit's scroll view can
apply the top inset again even with the correct pane frame. Disable
automatic inset adjustment on that scroll view and check the rendered
paper at both edges. Size tab actions with the row so a taller child
cannot overlap the toolbar or intercept page taps.

### Fit document tabs to the actual reader pane

A horizontal scroll view gives its children room for their ideal widths.
On a 320-point pane the fixed controls used to leave less room than the
first tab and its close button needed. Reserve the trailing controls and
close targets before sizing titles. For two tabs, fit both into the row.
For longer lists, keep the selected tab in view as the viewport changes.
Measure the tab and close frames against the scroll viewport, since a
button can be inside the window and still sit behind a neighboring tool.
Verify the selected document survives a divider drag and pane expansion.

### Reveal a document tab after the tab list changes

Removing an earlier document shifts the active tab even when its ID and
the width of the pane stay the same. Observe the ordered IDs and explicit
requests to reveal the document along with the selection and width. Avoid
tracking the scroll offset so readers can browse the strip freely.

The iOS system menu clipped the volume numbers of long titles even when
XCTest could find each button by its full name. Wrap the titles in the
reader's bounded panel. Check screenshots with a shared title prefix and
verify the selected row, tab and close button inside their own viewports.

### Verify panel shortcuts in consecutive simulator tests

On iOS 18.1 the contents test passed alone but Command-period failed
after the bookmarks test used the same shortcut. Send a standalone
Command key press before the chord, as the editor test does. Keep the
assertion that the panel disappears and run the two tests together.
Changing the app to end text editing did not resolve the sequence.

[Apple's XCTest key and modifier API](https://developer.apple.com/documentation/xcuiautomation/xcuielement/typekey(_:modifierflags:)-9ubn)

### Leave the map center usable in compact split panes

Raising the overview by the full height of the mode controls put it over
93 points of a centered card on a landscape iPhone. Measure the zoom row
independently. Try the Mac arrangement first, then put the mode buttons
above the zoom row to keep the overview at the bottom. If lifting the
overview would cover the center, start with its reopen button. Base this
decision on viewport size, independent of card positions, pan and zoom.

Check a centered freeform card and all control hit areas at equal split,
minimum width and full width. An overview can be inside the pane and
clear of every control while still hiding the card it navigated to.

### Match the visible MindMap when fitting a pane

Use CanvasViewport.zoomToFit for both layer navigation and the Fit map
button. Sizing from the full scrollable paper counts empty space before
the first card and caps small maps at 100%. If the Mac reading scale
would clip a card, only the explicit Fit action should center and shrink
the full set of visible cards. Keep the minimum pinch scale low enough
to reach that overview even on a very large map.

Check the Mac View menu and live key behavior when shortcut hints differ.
Command-0 invokes Actual Size, and Command-equals also zooms in. In a
landscape phone test, measure the pane using the two toolbar buttons
and their insets. The toolbar accessibility frame can extend under the
sensor housing.

When testing Fit after entering a child map, scroll cardEditor.form
if the new card's inclusion switch is absent. A short iPad landscape
sheet can defer creating the Organize section until it scrolls into view.

### Use the same MindMap scrollbar coordinates on Mac and iOS

Calculate the scroll range from the visible canvas and the card bounds
with 120 canvas points of padding. Native mobile scroll indicators also
count the extra paper used to center edge cards. Keep the grab offset
and range from the start of the drag as that paper moves. Observe the
scroll origin in the controls so a drag does not rebuild the card layout.

The split grip has a 44-point hit area. Test dragging the painted six-point
track in split and full views. Wait for an animated track jump to reach
its endpoint before checking the card. Pass the percentage as a predicate
argument so a quoted percent sign is compared literally.

Attach pointer hover tracking to the paper scroll view. On iPad, a hover
handler on the full-size transparent scrollbar overlay blocked branch
taps, finger panning and wheel scrolling even though both bars worked.
Exercise those three interactions alongside the scrollbar gestures.

### Carry live map coordinates through a pane swap

The saved-document fallback uses Fit when no card intersects a restored
viewport. Applying it to a live swap changed a view of blank paper from
120% to 60%. Keep the mounted canvas and its scroll position during a
swap. Use the resize path only when the viewport dimensions change.
Test both swap directions at non-default zoom between distant cards.

### Keep edge cards reachable after Fit

Test individual cards against the overview, mode buttons and zoom row
in viewport coordinates. A sparse map can have empty paper beneath a
control even when the bounding box reaches the corner. Leave that map
alone. On a collision, compare fitting above and beside the panel,
including room for the adjacent scrollbar's touch target. Prefer the
larger scale, then the shorter pan. Apply this adjustment to explicit
Fit and to a first opening when the cards fit at the Mac reading scale.

Check hittability with the overview still open. A six-point visual gap
between a card and the overview was insufficient when the card moved
into the horizontal scrollbar's touch area on a landscape iPhone.

### Direct PDF text drags on iOS

A programmatic selection can open the passage toolbar with the correct
excerpt while PDFKit leaves the text visibly unmarked. Check the actual
pixels as well as the card draft. Draw the temporary tint from page-space
line rectangles in the existing passage overlay so it follows scrolling
and zoom, clears when the selection changes and leaves Find markers alone.

Restrict the one-finger recognizer to Text Excerpt and check the initial
touch against the returned word's bounds. Blank paper should still scroll.
Preview the drag locally and publish one PDFKit selection on release.
Verify Hand scrolling, long-press selection and switching out of Capture.

After Redo on an adjusted highlight, XCTest returned a hit point of
(-1, -1) for Back at both 25 and 30 points wide. Check the enabled state
and window bounds, tap its measured center as for Undo and Redo, then
verify that the bookshelf opens and the edited passage persists.

### Adjusting a draft PDF selection

A selected card can remain active beneath a new text selection. Give the
handle overlay one explicit target at a time. A draft updates PDFKit on
release. Only a saved passage may issue a card edit and create Undo history.
Leave native long presses to PDFKit and hide saved endpoints during Find.
Keep the draft geometry with the surviving PDF view when the host changes.
Clear it on a new search even if the search matches the same words.

Use the Mac endpoint and stem calculations in page coordinates. Scale the
stem with the PDF and keep the knob and touch area in screen points. At a
viewport edge, clamp the touch area independently so the stem still meets
the selected text. Verify the excerpt in the editor after dragging both
ends, plus Undo and Redo after moving an existing highlight.

### Anchoring PDF actions during rotation

On iPhone, restoring the top reading position after rotation kept the
previous page visible but lost the selected line on the next page. Capture
the visible portion of the passage in page coordinates before resizing.
After restoring the reading position, scroll just enough to recover that
portion if it left the viewport. Skip this when the reader has already
scrolled away. Check both cases and reopen Edit Card after rotation.

Anchor the arrow to the painted knob. Its touch target may shift inward
at a pane edge. Draw the 40-point body and arrow outside the scrolling
buttons so clipping and the 44-point touch height do not change the
silhouette. Clamp the horizontal offset when a wider pane can show more
actions. Test by scrolling to Delete in a narrow pane and then verifying
that both Copy and Delete are visible in the expanded pane.

### Tapping rows in Cards on this page

The landscape iPhone list showed the new card title, but tapping the
center of the row left the picker open. SwiftUI plain buttons can limit
taps to the short label. Expand the label to the available row width and
give it a rectangular content shape. Exercise a tap near the trailing
edge and verify the title in the editor that opens after dismissal.

### Resetting the split grip

After a divider drag on iPhone, a double-tap wrote 0.5 to both the
binding and UserDefaults, while the displayed document pane stayed at
55 percent. Replacing the gesture recognizer did not fix the stale
layout. Read both AppStorage ratios in the workspace body before entering
GeometryReader and pass the current value into PaneSplit. Keep the binding
for writes on release. Measure the actual divider and the PDF heading
after a reset, then switch tabs and check the same reading position.
Start the test scroll on blank paper to avoid selecting the heading.

### PDF capture and drawing controls

Keep capture in the annotation group. A separate Done row shortened
the PDF viewport by 44 points each time the tool changed. The overlay
should only draw the rectangle. Attach its single-touch pan to PDFView
while active and give it precedence over the reader pan. Let PDFKit
receive pinches and other multi-touch gestures. Verify zoom changes
without creating an undo entry, then capture and undo a real rectangle.

The Mac scrolls the left annotation group independently of document
utilities. On iPhone the scroll view's accessibility frame can extend
into the status area. Exercise the swipe at the visible button height.
Check that Find stays put and both ends return when the pane expands.

Passing a separate State value to the full-screen drawing editor opened
Pen from the Highlighter shortcut. Store the tool, page and document
together in the presented item. Verify the selected segment after each
shortcut, including a different tool on the next presentation.

On the physical iPad Mini, XCTest clipped a landscape pinch in the
right pane to 127 points of height. Keep capture active during rotation
to portrait, pinch by 1.4 in the split pane and compare the second
heading before and after. The first can move above the visible area.
Check that the scale survives returning to Hand and Undo stays disabled.

### Image excerpts with selectable PDF text

A rectangle excerpt has two geometries. The original crop can include
white space, figures and several lines of text. Use the complete crop for
taps, and use PDFKit's actual text lines for the handles and action strip.
Resolve them during annotation refresh. Reuse the capture's page number
filter and paragraph normalization before comparing the saved wording.
Block expansion alone can return a picture's bounds when no text exists.
Do not let a drag replace corrected OCR or a composite image excerpt.

On release, update the text and page anchors through highlight history.
Keep the saved bitmap and its key intact. Check a second drag or Redo
after the stored geometry changes from one box to multiple lines. Undo
must restore the original crop and preserve comments added since the drag.

### Drawing in the reader without moving the document

Reuse the reader's PDFView and attach only the touch surface above it.
Switching to Hand should remove the surface so PDFKit can pan and zoom.
Keep the document visible when rotation would leave just the map. Prevent
navigation and document switches while a draft is open. Defer changes
from another window until the draft ends and keep the version check on
save. A draft stays in the current PDF when saving fails.

A tall viewport often contains two pages. Resolve the page under the
initial touch and use that index for the entire stroke, including eraser
samples. Recording a stroke must never call go(to:) on the touched page.
Undo or Redo can navigate to a page that's no longer visible. Discard
replays only the draft in reverse without navigating, so prior ink and
notebook highlights survive. Verify by drawing across the second heading
while the first page is still visible, then rotate and undo.

After dismissing the PDF replacement sheet on iPad, XCTest reported an
offscreen hit point for the visible Document Options button. Check the
frame against the window and tap its center, then verify the actual
restore and redo actions.

### Navigating with ink selected

A drawing view that owns all touches prevents PDFKit from scrolling and
can mistake the first finger of a pinch for a stroke. Make the preview
passive. Attach the stroke recognizer to PDFView and keep it possible
until lift. Fail it when a second finger arrives, or for finger input in
Pencil-only mode. Preserve coalesced samples for single-touch strokes.
Do not change PDFKit's scroll recognizer settings.

Keep all segments of a stroke provisional until lift, even if the path
leaves the page and comes back. Eraser previews can hide ink but must
restore its visibility on cancellation without consuming Redo. Exercise
a pinch with a pending redo and check that page scale changes. On a
portrait Mini, test scrolling before zooming back out because both sample
pages can nearly fit after the pinch.

Share PDFToolLayout between normal and drawing toolbars. Compare each
button center before and after entering ink when the full strip fits.
Reset the annotation tool at document load. A deferred file-path observer
can otherwise override the user's chosen next tool after saving a version.

In the rotation test, wait for the landscape drawing surface to change
height before checking toolbar bounds. Then verify the original portrait
surface and Undo frame have returned and Undo is hittable. The device
orientation notification alone can precede the actual button transition.

### Freeform PDF image excerpts

Keep a lasso in the starting page's coordinates alongside the ordinary
navigation rectangle. Use the same even-odd path for clipping the PNG,
checking character centers and hit testing. PDFKit's rectangular selection
can return words in the empty corners. Skip legacy block expansion and
text handles for this shape. PDF ink paths use coordinates relative to the
annotation bounds, including the stroke margin.

Handle taps and strokes in a single lasso recognizer. Changing the
failure order of the normal highlight tap and PDFKit double tap still
dropped occasional corners. Keep the lasso possible until lift-off so
two fingers can scroll or zoom. A card can save successfully
even when intermediate taps disappear. Count the vertices before closing,
inspect the preview and the editor image, and test cancellation separately
from a completed drag. Verify both transparent and opaque samples after
each quarter turn with a nonzero crop origin.

### Editable page crops

Keep the crop selection in upright preview fractions across rotations.
Use the original selection to decide which corner or interior is being
dragged. Commit only at the end. Convert through PDFView's displayed
crop box for the saved anchor, including the page's rotation and nonzero
origin. Save the same pixels shown to text recognition. A whole-page
scan should link by page only so it cannot intercept every tap.

Reserve height for the page by placing controls beside it in short, wide
sheets. Orientation notifications arrive during the rotation animation.
Wait for the window orientation, page aspect ratio and button hit targets
before comparing selection sizes or taking a screenshot. A transient
zero-width pane also needs a finite toolbar layout.

### PDF text boxes and drawing history

PDFKit converts free-text font colors when it builds a default appearance.
Even an unsaved blue annotation can return RGB (0.017, 0.198, 1). Match
our own boxes to the closest palette swatch. Compare the color after a
drag and again after reopening the saved PDF. A check of the initial
appearance alone misses the change to black on the first move.

Track before and after annotations for undo. A box can change repeatedly,
so compare its current value with its value at the start of the draft.
Adding then deleting a box must leave Save disabled. Replay only the
draft on a clean copy of the source and verify the saved annotations
before replacing the book. Leave other apps' annotations alone.

### Select Area in the document toolbar

The Mac's Select Area icon matches Table of Contents. The annotation
button sits immediately after Text Box and starts a text selection
at the first word's handle. Use the shared line resolver on release.
Keep the ordinary Text Excerpt drag precise and leave image capture
on its own gesture.

On a compact iPhone, choosing a tool from More can reveal it at the
trailing edge of the strip. XCTest reported the selected button as
unhittable even with its frame inside the strip. Check the selected
state, frame and result of tapping visible screen coordinates. Verify
the tool changes after scrolling in both directions and returning
from an ink draft. Keep the document utilities stationary.

### Notebook toolbar geometry

Check symbol centers as well as toolbar height. The Mac uses different
widths for annotation tools, utilities and the bookmark disclosure. Share
the Mac dimensions and give adjacent touch targets the intervening space.
Keep the bookmark and its chevron 24 points apart at full width. Use the
same leading inset and tool group divider for the ink draft so the pen
stays under the finger when the toolbar changes.

Test both sides of the scrolling threshold, including reflowable books
and single panes. Measure the visible buttons in the running app. Check
that each target fits within the window and that opening the edge panels
does not displace the toolbar.

In the compact EPUB reader, XCTest reported identical frames for
the offscreen Text Box tool and the visible Table of Contents button
after closing Reading Appearance. An accessibility scroll failed on
the fixed button. Wait for the panel to disappear, check the button
is outside the scroll strip, tap its visible center and verify that
the requested chapter becomes available.

### Study menus in split workspaces

The Study toolbar and the document toolbar can be on either side of
the divider. Capture the owning pane's bounds along with the trigger.
Resolve the trigger in that pane's coordinates and clamp the bubble
there, including when the panes are stacked. Keep dismissal available
across the rest of the window.

A vertical ViewThatFits inside a maximum-height frame expanded the
popover background to the bottom of the iPhone even though the menu
rows were compact. XCTest reported the inner rows' 206-point width
and missed the blank space. Measure the padded menu content inside
one scroll view, cap its height to the available space, and check the
actual viewport and rendered bubble. Give submenu back buttons distinct
accessibility labels so they cannot be confused with toolbar triggers.

Present the MarginNote destination prompt, file picker and conflict
review on the enclosing navigation stack. Both the shelf and an open
notebook must be able to request the same import without dismissing
the reader on cancellation. A newly imported notebook can open in
Document Only on a phone. Reveal the study pane before checking cards.

### Physical iPad pane swaps

On the Mini, swapping panes from the anchored notebook menu could
freeze the app and continuously log an AttributeGraph cycle. The same
tests passed in Simulator. Deferring the swap alone still reproduced
the loop with a zoomed map. Limit identity changes to the moving
toolbars and divider. Keep the live PDF and map in the same layout.
Check both swap directions, the mirrored divider position after the
transition, Find at its visible location and the same map center at
120% zoom. Watch Xcode's staging log during a stall because a repeating
cycle can fill gigabytes before XCTest times out.

### Document Options inside a split reader

Measure the ellipsis in the owning pane's coordinates before clamping
the 205-point menu. A panel can be entirely inside the window and still
cover the map after a pane swap. Check the panel edges against the
document toolbar after swapping unequal panes. Give each submenu its own
scroll position and a distinct back label. Let the title take the
remaining row width. A separate spacer before the chevron charged an
extra gap and wrapped More document actions at the default font size.

After hiding printed page numbers through the submenu, XCTest returned
a hit point of (-1, -1) for the visible Undo button. Scope the toggle to
the document toolbar, wait for the named Undo and Redo history actions,
then tap the visible centers and verify the resulting state. Check the
actual printed footer in the before, hidden and restored screenshots.

### Map zoom and mode button alignment

Use a single set of metrics for the painted zoom row and its corner
layout. A fixed 44-point button width made the 120.5-point capsule
176.5 points wide, forcing the overview up even when the Mac row fit.
Use the wider row for accessibility. Keep the 44-point touch height
separate from the 26-point capsule and 36-point circles. The circle
centers sit five points above the zoom row for their bottoms to align.

On a landscape iPhone, the scroll view's accessibility frame can extend
under the sensor housing. Measure the usable leading edge from the Back
button's center minus its 23-point inset. Allow for subpixel rounding
when checking button sizes. Use full-screen captures after rotation
because application-only captures can contain part of the previous
orientation even after the controls have moved.

### Keep the map readable above the PDF Find keyboard

An equal split on a landscape iPhone left only enough room between the
layer picker and the zoom row for a 7% map. When the PDF field has focus
and the whole map pane is short, use the same preview as MindMap search.
Hide the floating controls and omit their frames from the fit calculation
together. This lets the two sample cards use the Mac opening scale of 60%.
Leave the map query, selection and manual zoom alone.

Use the height below the pane header, including any detached action row.
Check the card widths while typing, then verify the controls, zoom and
card centers after submitting. A check only after Return misses the bug.
Keep testing a taller split where the controls should remain usable.

### Opening MindMap position during PDF Find

On iPad, the keyboard changed the SwiftUI map height from 650.5 to
606.5 to 247.5 points. Even the keyboard completion notification arrived
while the underlying scroll view still had its previous height. An anchor
resolved in that frame shifted the first card by 115.5 points after
submission. The intermediate offset also looked like a deliberate pan.

For an untouched opening fit, wait for the scroll view height to match
the viewport before resolving the anchor. Bound the wait, cancel it on
the next resize, and keep manual pans and focused search results on their
own paths. Compare both card centers and the zoom before and after PDF
Find. Check the visible area above the iPad keyboard as well.

[SwiftUI scroll positioning](https://developer.apple.com/documentation/swiftui/scrollposition)
describes how content size changes affect point-based scrolling.

### Search jumps during map resizing

Changing scope on a compact screen can resize the search bar while a
folded match becomes visible. The resize handler restored the old paper
origin after the search had already centered its result. Give the active
match priority over the saved origin during resizing. Preserve ordinary
panning when search is closed. Check both scopes with a distant child on
a zoomed freeform map. A correct result count can coexist with an empty
viewport.

Measure search centering against the zoomed layout slot. A tagged
match reserves 20 pt for a roughly 14 pt badge plus 8 pt of connector
clearance. The action row reserves at least 27 canvas points even when
its buttons are shorter. On a landscape Mini at 179% the visible union
of the card and a button ended up centered 13.5 screen points above the
slot. Use the measured card width to convert those insets to screen
points before checking the center.

### Selecting multiple MindMap cards

Anchor the selection targets to the painted card bounds before adding
space for connectors. Resolve the anchors in the viewport after zooming
and scrolling. Keep the group separate from the reader's current passage
so sweeping across cards cannot jump the PDF or open a card editor.

On iOS, a fully transparent shape returned a non-finite accessibility
frame after clearing selection. Give each target a stable Color.clear
surface with a rectangular content shape. Draw its selected state in an
overlay. Test a second tap after zooming and clearing, and check both the
selection count and the original reader position.

In the branch drag test, Redo centers the moved branch. Fit the map
before starting the next drag so the iPad Dock does not capture the
press at the bottom edge.

After tapping the layer menu and overview, explicitly hover over blank
paper before sending the iPad simulator a wheel event. Waiting longer
after scrolling alone left the center card stationary. Check that the
card actually moves and that zoom stays constant. See Apple's
[XCUICoordinate pointer actions](https://developer.apple.com/documentation/xcuiautomation/xcuicoordinate).

On compact screens, a press four percent in from the right can land
inside the scrollbar. Leave room for the 44-point hit area and split
grip while keeping the press within half a menu width of the edge.
Verify the menu still shifts inward and remains inside the pane.

### Keep fitted branch targets accessible

On a landscape iPad Mini, moving the map up to clear the overview put
the first insertion target in the system autoscroll area. The device
recording showed the target sliding down during the hold. Compare the
space beside and above the overview after allowing for the layer button,
the mode controls and the zoom row. In an equal split, all three sample
cards fit beside the overview at the Mac's 150% scale on the Mini.

Test a real drag and hold on the first card in both orientations. Reset
the split to equal widths and open the overview first. A previously
widened map can conceal the problem. Also fold the new parent and expand
it again. When a fold hides the selected child, use its nearest visible
ancestor for map focus. Jumping to the first unrelated root put Expand
under the overview on a landscape iPhone.

### Keep Select mode shortcuts in the active pane

Register only the commands for the current map mode. Match modifiers as
well as key input, and check ownership again when a deferred command runs.
A text field or a sheet can take focus before the next main queue turn.
On macOS, a custom PDF mouse handler can return before PDFKit takes focus.
Make the reader first responder on a page click after excluding its toolbar.
Verify ⌘A highlights PDF text while the map selection stays unchanged, then
click a card and verify ⌘A selects the unfolded cards.

On the iOS 18.1 iPhone simulator, XCTest reported sending both named Escape
and U+001B without dismissing Select mode. Test the registered UIKit action
in a hosted window and press Escape directly in Simulator as well. Exercise
the copy callback with an injected destination to check ordering without
replacing the device clipboard.

On the Mini, a SwiftUI task could run before the selection view joined
its window even after yielding. Tracing the same key sequence showed a
nil window on entry and a successful registration on the next card tap.
Register the selection shortcuts once in didMoveToWindow with an action
already installed. Repeating that on every update steals focus back from
the PDF. Exercise both a fresh launch and entry after another map test.

[Apple’s first responder guidance](https://developer.apple.com/documentation/uikit/uiresponder/becomefirstresponder())

### Shared notebook divider and edge tabs

Use the same visible arrows, dot and capsule on Mac and mobile. On touch
screens, resolve drag, double tap and single tap exclusively over the whole
capsule. Reserve a neutral area around the center dot. Test a drag starting
on a chevron and a tap on the painted symbol, as well as the full 44-point
targets. Wait for the pane to disappear after a single tap because the
second tap can still reset the split. Determine orientation from the
divider identifier. The arrows share a row in both orientations.

The Mac grip sits 74% down the workspace. Raise it on short mobile windows
to clear the overview. Stop the map scrollbar above the grip or the edge
tab so its painted track stays next to the edge. Check both scroll axes,
a pane swap, and reopening each pane at the last committed width.

### Keep a continuous Mac PDF at the same reading position

When an auto-scaled PDF changes width, PDFKit can center the page and move
the visible passage. Capture the page and point at the top of the pane
before resizing. The badge may already show the next page. Convert the
point back after layout and constrain the clip view directly to avoid
adding history or saving an intermediate position. Pin the document start
during animated size changes to prevent accumulated pixel rounding.

Exercise repeated split changes at the start, across a page break and
partway down a later page. Compare the page and offset in PDF coordinates.
The scroll bar fraction changes as the number of visible lines changes.

### Open the MindMap from the visible layout

Keep the actual selection separate from the first card used as a
fallback for keyboard navigation. Centering that fallback at 100% on
first open pushed the next card under the controls on a landscape
iPhone. Use the Mac viewport calculation when opening without a target
or saved position. Keep its minimum reading scale for large maps. If the
center falls between distant branches with no card visible, use the
first card in outline order. Dictionary iteration order can vary.

Check first open before touching Fit or resetting the divider. Reopen
the same notebook and compare card positions and zoom. Tests of a
specific zoom step should first select Actual Size. Measure inline link
taps relative to the rendered card width.

### Keep MindMap search stable across split changes

Measure the scope and navigation controls with the current labels and
match count. Move navigation to a second row only when the remaining
width would crowd the field. Keep one field in the layout so a resize
preserves typing and selection.

On iOS the split handle can paint over a panel attached to the map.
Resolve both the pane and button anchors in the workspace overlay, then
position and constrain the panel in pane coordinates. Test the actual
divider drag and return to equal panes with a double tap. Setting the
split fraction in launch arguments overrides subsequent saved changes.
Check that results show note link labels without internal URLs.

### Keep a search match and its actions visible together

A search jump can unfold a branch and then attach the card action row.
Use the updated layout slot when the toolbar owner changes. The title
and text accessibility frame excludes the row, so test their union when
checking centering. In a short split, reserve space above the card for
the layer picker and floating toolbar when it fits. Check the zoom row
too. A toolbar can be inside the canvas and still cover other actions.

A landscape phone with the software keyboard can leave just 86 points
below search. Preview the card without floating controls until there is
room. Measure the whole space below the search bar, including a detached
action row, so showing the row cannot trigger its own removal.

### Keep the PDF Find page and selection in sync

On Mac a PDFKit page notification can arrive during updateNSView or
never arrive when both pages are visible. A search could highlight the
second match while the badge still said page one, then scroll back to
page one on the next refresh. Deliver the selection and its page together
after the update. Check the document, result identity and requested index
before applying queued work. Set the coordinator's page alongside the
binding so it will not treat the change as another navigation command.

Test a two-page PDF with text near the page boundary. Check the selection,
visible page and binding after stepping in both directions. Keep the
saved top edge separate from the page of the selected match.

### Share notebook Find geometry without losing the active field

On the Mini, a landscape keyboard left room for a single-line result
but the layer picker and floating toolbar covered a longer result and
its action row. Compare the full pane height with the zoomed match,
including the dock even when preview temporarily hides it. Measuring
only the visible dock makes a borderline fit alternate on each layout.
Reserve a detached row at its own scale. Wait for the scroll view's
height to match the new viewport before centering a rotated search.
Check both typing and returning to the card actions with a match arrow.
In a 241-point landscape pane, the toolbar still overlapped the dock
after keyboard dismissal. When only the card and actions fit, reclaim
the layer picker's top inset for both centering and toolbar placement.
Restore the other controls when the selection clears or space returns.

An iPad simulator trace showed a center tap aimed at y = 90 arriving at
y = 109 while rotation was still moving the window. The 16-point field
occupied y = 82 through 98 within a 44-point row. Wait for the rotated
window and a hittable field using the shared rotate helper. Test continued
typing without another tap and refocusing after a scope change separately.
[UIKit reports rotation as a size transition](https://developer.apple.com/documentation/uikit/uiviewcontroller).

A larger frame alone leaves the field's padding inactive. Put a focus
action behind the query and magnifier, ending at the next control.
Leave the native text field in front for caret placement. With the
rotation wait unchanged, the original bars missed both a tap four
points below the MindMap row's top and a tap four points above the PDF
row's bottom. Verify both edges and the icon after dismissing the keyboard.

Keep one search field mounted as the count changes. Measure the navigation
controls using the rendered counter. Reserve a gap for a scope picker
only on the map. The PDF version has no picker or results menu. Test long
counts at the minimum split and return to one row at wider sizes.

Refresh the AppKit field coordinator's callbacks when the SwiftUI view
updates. Verify Shift-Return and Return with at least three matches.
Two matches alone cannot distinguish stepping forward from stepping back.
Keep touch submission on iOS available for excerpting the matched text.

When a Find jump unfolds a MindMap card, the selected card's action row
changes both the card frame and the size of the scrollable paper. Capture
the selected match, jump revision and dock state with the layout. Scroll
after SwiftUI installs that layout. Reading a live toolbar binding from
an earlier frame can leave an iPad match about 27 points off center.
Test by switching twice between Title Only and Content Only at non-unit zoom.

### Keep the targeted PDF passage on rotation while its menu is open

Suppressing the whole saved highlight to hide its action strip also
removed the page bounds ReaderPDFHost uses before PDFKit resizes. An
iPhone rotation then left blank paper under the menu and no actions
after dismissal. Preserve the menu target's geometry, including for
secondary clicks without a prior card selection. Hide the controls and
detach their scroll observers while input belongs to the menu. Continue
to ignore lines outside the old viewport.

### Register keyboard input before testing Reading Appearance cancellation

An iPhone simulator trace of the failed Command-Period check showed the
Command key arriving before the reader registered its shortcuts. Only
the successful runs had a matching Command-Period event. Send Escape
with no panel open on page two, before the appearance preview, rotation
and touch cancellation. Then send Command-Period once on the reopened
panel and verify dismissal, Save Copy and the original bookmark. Keep
the shortcut assertion independent of the touch fallback.

### Keep the linked preview on its own map layer

Passing the whole notebook to Study draws child map members beside their
anchors and loses inferred parents from ordered mind links. Use the same
`MindMapLayers.Index` as the reader. Resolve the destination layer before
revealing folded ancestors, including when Find jumps across layers.
Keep local folds by card ID so a layer switch preserves them without
writing display-only parents or preview folds to the database.

The sheet and notebook behind it can both expose the same controls to
XCTest. Scope queries to the linked preview, then wait for the rotated
window to contain the picker before checking the menu and tapping it.
Check that Select copies only the displayed layer and that Close leaves
the notebook's original layer and folds intact.

### Opening a linked note after clearing the preview selection

Tapping blank paper can leave a linked MindMap preview with no selected
card, including after following another link into a different notebook.
Keep that empty selection visible. Like the Mac, resolve Open in Main
MindMap to the selected card or, when empty, the original link target
(`source.cardID`). Browsing or closing the preview must leave the main
notebook alone. Put the 44-point hit area inside the button label and
test a tap near its edge after clearing the second notebook's selection.
Verify the original card and its actions appear in the main map.

### Keep the visible PDF pages alive after saving an annotation

An iPad simulator crash after saving a moved text box went through
`_UIAXBroadcastMainThread`, `UICGPDFNodeAccessibilityElement` and
`CGPDFTaggedNodeGetBounds`. Replacing the displayed PDF while UIKit
was still inspecting its tagged content invalidated the page tree.
A missing editor surface alone also passes when the app has exited.

Apply the verified version's file path to the existing live drawing
session. Ink and text edits are already on those pages. Check that
the same document is mounted and the database still names that save.
Reload an external replacement or restore normally. Reconcile the
notebook marks and test the visible page's accessibility, page identity,
zoom, and a separate fresh open of the saved bytes.

### Dismissing the PDF note menu across panes

A dismiss layer inside PDFView's SwiftUI overlay did not cover the study
pane or document toolbar. Tapping Notebook Settings opened a second menu
while the saved note menu stayed onscreen. Use the workspace panel for
input and the actual PDF viewport anchor for placement. Convert the local
passage point to workspace coordinates and use the same divider clearance
as the passage strip. Keep the notebook's view and file shortcuts suspended
until the menu closes.

Measure the underlying controls before opening the modal menu. A hidden
accessibility element cannot provide the divider frame. Check an outside
tap, keyboard cancellation, and view switching after dismissal.

### Secondary clicks on saved PDF notes

On iPad, a secondary-button tap recognizer on PDFView can lose to PDFKit's
text menu. Check for a note at the touch before giving that recognizer
priority over competing gestures. Preserve PDFKit's ordinary text clicks
and long presses. Resolve the passage under the pointer before consulting
the selection. A previously selected passage can belong to the same card.

Hiding selection actions alone leaves the saved highlight strip visible
under the menu. Suppress the saved strip and handles while the menu owns
the PDF pane. Exercise both the touch button and an iPad right-click after
clearing the selection. Delete the second excerpt of a two-passage note,
verify the first survives, and undo the deletion.

### PDF passage actions beside the split divider

On an equal iPhone split, the selection toolbar could fit inside the PDF
and still overlap the divider buttons by 13 to 15 points. Reserve their
full touch targets, including the restore button when a pane is hidden.
Use the same grip center as the workspace and resolve it in the PDF
viewport during layout. Scrolling needs no SwiftUI geometry updates.

Keep the strip close to a Find match by using the gap normally reserved
for selection handles. Check the selected pages and bounds first, and
preserve the full clearance for draggable handles. Exercise both pane
orders, compare the accessibility frames and tap the last action after
a tab switch. A visible button can still lose part of its touch target.

### Keeping PDF selection actions visible in narrow panes

Measure the rendered row, including the two iOS actions after Research
and the strip insets. Try the Mac spacing first, then reclaim the gaps
before wrapping whole groups. An equal landscape split can be only 366
points wide on iPhone. A 320-point document pane needs more than one row.
Use the measured height to check both sides of the passage and its handle
targets. A wrapped toolbar must not cover the range being edited. Retain
the scrollable row when neither side fits, and keep the saved-highlight
strip's offset during recoloring. Cache measurements for the current
selection so scrolling PDFKit doesn't rebuild the hosted buttons.

After Undo Delete Emphasis, XCTest on iPhone can request an accessibility
scroll to the stationary Find field and report a hit point of (-1, -1).
Tap the visible field center, verify the resulting query and exercise
the restored emphasis. This checks what a finger can actually reach.

### Undoing notebook deletions on iOS

Record a deletion in the same history as title edits and branch moves.
Otherwise Undo after a deletion edits the previous card. Capture the stored
row before deleting it, since editor drafts and projected parents can differ
from SQLite. Save only the changed parent and mind-link fields of neighboring
cards so a later comment survives restoration. Deck memberships cascade on
delete, but review schedules remain. Restore membership timestamps directly
to preserve ordering. Validate graph changes inside the write transaction
and move the history entry only after commit succeeds.

### Keep title shortcuts local to the editor

Let UIKit handle Command-Z and Shift-Command-Z while the inline title
editor is active. Disable the notebook shortcuts until save or cancel.
Some keystrokes reach the text view through pressesBegan without invoking
a custom UIKeyCommand. Route those presses to the field’s existing undo
manager and forward unrelated keys and marked text to UIKit. Test with
a single physical keystroke, then verify notebook undo resumes on save.

### Keep one history entry per card save

Capture the stored parent before applying a projected editor draft. An
imported document root can be hidden on the map. Capture the persisted
result after SQLite normalizes dates and the link editor trims labels.
Record the operation only after the transaction commits. A direct swatch
tap changes just the color. An editor save groups the changed fields,
references and new deck membership. Replay only those changes, keeping
formatted comments with their plain text and passages with their marks.
Check for changed fields and reused link IDs inside the same transaction.
Remove an automatically created review schedule only if it is still
untouched and the card has no remaining deck memberships.

### Check the full action bounds in the fitted card editor

In the 440 × 520 iPad editor, the standalone formatting row and form
insets put the bottom of Delete 45.5 points below the sheet even for a
short plain card. Put the formatting action in the comments heading
and keep room for a 44-point tap without covering the text editor.
Preserve scrolling for excerpts, images, rich text and additional tags.

Measure the entire action against the form before scrolling. After a
rotation, wait for the sheet to recenter before tapping a swatch. The
orientation notification can arrive while the controls are still moving.
Scroll through the form’s side margin in UI tests. A drag starting
25 points from its left edge landed inside Add tag on the fitted iPad
sheet and left the lower card links row offscreen.

### Show the full saved excerpt while editing

A four-line passage label hid the entire second passage after a blank
line. Render the complete wording in the shared Mac excerpt box. Give
Passages its own target in the heading so the user can reach it even
when the excerpt is taller than the sheet. Verify the preview changes
with the draft order and reverts on Cancel.

For scans with text, size the displayed image independently of the
thumbnail request. Changing the decode limit when expanding would start
a new load. Keep the compact layout and the excerpt input in place when
the user clears all text to type a correction. Scope image checks to the
editor form because the outline can show the same scan underneath.

### Restore the crop source after rotating an iPad

The reader can move to the next PDF page while a crop sheet keeps its
original page. A correctly saved card alone cannot bring the highlight
toolbar back. The toolbar only lays out against visible page rectangles.
After inserting the reviewed crop, reveal the card when its source page
has changed or its region is offscreen. Leave a visible crop in place.
Check both the PDF page number and the saved toolbar after rotating twice,
then undo and redo the capture and inspect the saved image.

### Keep the requested reading point across tall PDF layouts

On the Mini, a two-page document can fit entirely in a portrait split.
PDFKit clamps the scroll offset to zero and can report the second page
as current. Recomputing the next resize from that temporary position
moved the heading 681.5 points offscreen in landscape. This happened
with the crop sheet closed as well as after Cancel.

Remember the requested page-space corner and active page together
with the scroll offset and scale PDFKit actually displayed. While that
viewport is unchanged, use the requested position for the next resize
and for saving. Ignore intermediate page notifications during layout.
Clear the remembered position on navigation, even if both pages fit and
the jump cannot move the scroll view. Test the actual PDF coordinates
after shrinking, not just the value returned for persistence.

### Preserve the continuous reading edge when changing PDF modes

Switching to Single Page fits the active page and loses the original
scroll offset on both Mac and mobile. The page badge and selection can
stay correct even when the passage moves. Save the active page and the
continuous top edge separately before PDFKit lays out Single Page.
Use page identity to validate a return and discard the saved edge when
the user navigates, including an explicit jump to the same page.
Check a real heading before and after the switch and a page break where
the previous page is still visible above the active page.

### Record the passage when leaving a history entry

Page numbers alone lose a scrolled passage and cannot distinguish two
jumps within a page. Store the active page and the top page with its
crop-box offset. Update the departing entry on Back or Forward, keeping
the rest of the path. Keep PDFKit objects out of the per-document trail
because switching tabs can replace the PDFDocument.

On Mac a SwiftUI redraw of the history arrows can still carry the
previous badge. A live trace showed the correct 32-point restoration,
then a jump to page two followed by a jump to the top of page one.
For readers driven by history commands, treat the badge as an output.
Exercise stale badge updates in a mounted reader and inspect the settled
position after jumping from the live Go to Page panel.

In the iOS 18.1 simulator, Command-G could miss the reader even when
repeating only the page navigation test. A keyboard delivery trace showed
SpringBoard matching the shortcut in four failed iterations. In three of
those, the reader registered its keys roughly 340 ms after the shortcut.
Sending Escape immediately before Command-G was still intermittent.

Send unmodified Escape while the initial page badge is visible, before
the existing wait for it to disappear. This gives the simulator time to
register the reader's commands. Then send Command-G once and verify the
actual page field, Back and Forward. Keep checking the keyboard path
independently of tapping the badge. Changing the app's command priority
did not resolve the simulator routing issue.

The number pad moves Go to Page while its field is already hittable.
On iPhone an early tap hit the dismiss backdrop. On the Mini, typing
directly caused XCTest's default interruption handler to tap Cancel.
Scope the controls to the expected alert, wait for consecutive matching
field frames inside it, then tap and type. Check the trace for an
automatic Cancel before diagnosing a missing Go button as an app bug.
[Handling UI interruptions](https://developer.apple.com/documentation/xctest/handling-ui-interruptions)


### Preserve individual PDF annotations when merging on mobile

An imported card can combine several comments and replace neighboring PDF
rectangles with a single line. Comparing the result to the original marks
will then offer the same annotations on every scan. Store a digest of each
input's rectangles and original comment on the merged card. Scope those
digests to the current document and notebook. Removing the card releases
its inputs and changing a source comment makes that annotation new.

Keep PDFKit objects on the scan actor. Compute adjacency there using the
Mac's document palette, original pen colors and text between marks. Pass
only values to the preview and writer. A skipped, already imported or
deselected annotation breaks a run. Preserve comment order when removing
duplicates. Test both merge representations, selection gaps, Cancel from
both questions, edits, rescans and the migration from schema 16.

### Keep provider files alive for bookshelf drops

Start each item provider request inside the drop handler. A URL returned
by a file representation is temporary and expires when the completion
handler returns. Copy it to a unique staging file inside that callback.
A provider offering only a file URL can refer to the original. Coordinate
the read with security-scoped access and never move that original.

Capture the active library and folder when the user drops the files.
Consume staged copies in drop order even if providers finish in reverse.
Feed them to the same importer as Files, one conversion at a time, and
clean up on success, duplicates and failures. Test a delayed first item,
a damaged file between valid ones, repeated content, and a real drag into
an empty folder. Keep the hover border out of hit testing.

### Queue automatic PDF highlight questions in the importing window

Only newly added source PDFs should trigger a scan. Reopening an existing
book, reconnecting its source and converting an ebook are different events.
Use the saved PDF and the manual preview’s candidate count. A PDF link or
a widget with a description alone must not trigger card creation. Defer the
palette pass until the scanner encounters a supported mark.

After a multi-file drop, allow the duplicate or failure alert to close.
Wait for the importing window’s presenter and transition to clear before
each question and before opening Study. Process one preview at a time,
preserve the reader’s notebook and open only the last successful shelf
destination. Keep the current document and library identity with each
scan. Skipping a slow scan must discard its late result while preserving
the source and its annotations. Test skipping one marked file and accepting
the next in a drop containing duplicate bytes.

### Accept the registered FictionBook type on mobile

On the Mini, org.fictionbook.fb2 conformed only to public.content.
The default filename lookup requires public.data, so it returned a
dynamic identifier and missed providers offering the registered type.
Include both specific identifiers in the shared Files, Open Document
and drop list. Keep the share-sheet registration narrow.

To reproduce on a clean simulator, export org.fictionbook.fb2 under
public.content alone in a temporary test host. Check the registered
identifier and the default lookup independently. Drop an extensionless
file with only the registered type and verify the retained source bytes.

### Distinguish MarginNote backup packages from ZIP files

MarginNote 3 exports com.qreader.marginnote.marginbackupall as a
com.apple.package. On a system with that declaration, looking up its
extension with the default public.data constraint produces a dynamic
identifier. Resolve the specific package for the Files picker and Open In,
and test with the owner's declaration even on a clean simulator.

A provider can deliver a directory or an archive. Keep the coordinated
read open while snapshotting a directory, reject links, preserve nested
file paths and check the retained ZIP against the original bytes. Continue
to copy existing archives unchanged. Only accept a directory for the
specific backup extension. Keep ordinary folders out of the document picker.

### Exercise Open In from another app and clean up only Inbox copies

XCUIApplication.open launched MarginGraph with a runner file URL on the
iOS 18.1 simulator but did not deliver that document. Present the system
share sheet from the foreground test runner and select MarginGraph. Check
the built bundle's registered types too. The system declaration for .md
can take priority over extra extensions on the same imported identifier.

Opening in place can still deliver a copy in the recipient's Documents/Inbox.
Leaving it there doubles storage and causes later handoffs to pick up numeric
suffixes. Coordinate the read under security-scoped access and convert the
managed copy after leaving the coordinator. Limit cleanup to regular files
directly inside the app's own Inbox. Test with an unrelated folder named
Inbox and verify the sender's bytes after a repeat handoff and cancellation.

Keep URLs ordered in the receiving window, wait for pending editors and
annotation questions, and check the library again before consuming them.
Reopen identical content in its existing folder without adding another
notebook or offering to reimport the same marks.

Give each automatic highlight question its own presentation state keyed
by the book. Reusing one Boolean can leave a disabled shelf after Skip
when the next scan completes during dismissal. After a package merge,
wait for either Restore study pane or Toggle Outline before deciding
whether the compact reader needs to expand its study pane.

A populated iPad can show only a few share cells. Scroll the apps row
to More. In the full Apps list the exact app name is a child of a table
cell. Scroll its row into view before tapping. An offscreen child label
can report a placeholder frame in the first visible row.
Wait for the destination row to stop moving and fit inside the table
before tapping its center. On the Mini a hittable row could still be
moving, and tapping during the scroll left the Apps list open.

### Draw imported PDF highlights once

Mac removes imported marks from a managed PDF. The mobile scanner must
keep its source intact for selective import, rescans and deletion. A native
PDF highlight multiplies with the card overlay, so changing the overlay
opacity alone cannot reproduce the Mac pastel. A converted underline can
also leave a vivid line across the card highlight.

Remember the original page and digest before page-number filtering or
merging. Match older digests and exact legacy regions with their comment.
Cache only relevant pages of the live reader PDF, avoid scanning during
scrolling, and hide matching display and print appearances while the
current notebook supplies the card. Restore the original flags on removal
or document change. Leave notes, ink, skipped marks and initially hidden
annotations alone. Compare the source bytes, exported PDF, edited and
moved passages, and the actual rendered colors for both a yellow highlight
and two green underlines merged into a single card.

### Keep imported marks attached across PDF versions

A PDF writer can round annotation corners while PDFKit keeps the original
quad width. In the two-underline fixture, the left edge moved from 108.5888
to 108.59 points. The right edge crossed a rounding boundary, so hashing
rounded corners still offered a duplicate and drew the underline again.

Keep the reader and scanner on exact digests. At a version switch, compare
the actual marks in the outgoing and incoming PDFs on imported pages only.
Require the same type, comment and line count and a unique match in both
directions within 0.01 points per edge. Update only the remembered source
digests inside the document transaction. Preserve the edited card and both
source files. Exercise failed writes, a different book, a genuine move,
changed comments, competing near matches, and ink save, replace, restore
and redo. Check the visible highlights and rescan at each step.

Refresh the notebook graph before opening a changed file path, including
a tab reopened after another window replaced its PDF. Reloading only the
book list leaves the reader using the old annotation digests. Draw the
refreshed cards on the new PDF once and defer the swap during ink drafts.

### Compare saved card snapshots at database precision

SQLite stores dates as floating-point seconds since 1970. A round trip
from Foundation's reference date can change the last fractional bit.
For an unchanged-card assertion, read the baseline back after insertion
and check its expected fields. Compare the whole stored card against that
baseline after each operation, including its timestamps.

### Keep card drafts and navigation local to each reader

A refresh from another scene can replace the list behind an open editor.
Capture the original card when presenting the sheet. Looking up its ID in
the latest list can hide a conflict or make a deleted card look new. Inside
the write transaction compare each edited field against the opening value.
Keep notes with their formatting and passage text with its geometry. Merge
independent changes into the stored card and record only this save for undo.
Do not publish another change while consuming a reader refresh.

Opening a second iPad reader can narrow both windows to document-only
layouts. Scope automation to the intended scene, restore its study pane
when needed, and verify the first reader again after closing the second.
An interrupted Split View run can restore two identical test shelves.
The first shelf can start before the second scene is connected.

### Check the visible writing box after sheet layout

On the landscape Mini, the underlying text view measured 182 points high
during editing while the rendered notes field was only 98 points high.
The 158-point space above the keyboard could fit the field. Tracking only
the caret left the second paragraph just above the Done bar and hid the
bottom of the box. Intersect the field with its SwiftUI container and
check again after layout changes. Reveal the beginning of a tall field
when editing there, and follow the caret farther down.

Use the keyboard notification in window coordinates. A keyboard layout
guide can still have a zero frame at that point. Verify inputs against
both the keyboard and its accessory. Scroll an offscreen Formatted notes
button into the form viewport before asking XCTest for a hit point.

Check the plain card again after cancelling a draft on the Mini. A
horizontal ViewThatFits in the formatting button can expand vertically
inside a fitted form. Bound the accessory row and plain writing box so
the title, notes and tags retain their spacing. Exercise tag entry after
reopening and check that the action stays inside the form after rotation.

### Notebook shortcuts across layout changes

Register view shortcuts on the workspace so hiding either toolbar leaves
the commands available. Remove the registrations during inline edits,
selection, ink and modal controls. Keep the mode labels and key equivalents
shared with the Mac View menu.

On iPhone, entering Three View from Split View leaves the command named
Show Outline, but its destination changes from the card list to the compact
sidebar. The keyboard command kept opening the list even though tapping
the toolbar opened the sidebar. Give the shortcut the identity of its
current action, including changes caused by resizing. In UI tests, check
the sidebar search field after toggling twice and verify that the original
PDF page returns. A selected Outline icon alone also matches the wrong list.

### Open Document in a notebook window

Use the Mac File menu titles and keys for the window's commands. The
shelf Import button only adds a book. Open Document must also navigate
to it. Deliver picker results through the window's existing Open In
queue so conversions, highlight questions and package prompts finish
in order. Save the library and folder for the whole selection. Opening
a duplicate first can change the displayed folder before the next file
starts. Never move the duplicate or import later files into that folder.

The library manager is an in-window overlay. Disable underlying controls
while it is open and suspend file shortcuts during inline edits, ink and
selections. Test the manager from page two as well as from the shelf,
including cancellation, title undo and a populated library list.

Keep one alias field in the library manager while rotating or resizing.
Use the Mac field width and spacing when the measured buttons and status
badges fit. Reposition the same controls with a SwiftUI Layout so a change
of width preserves focus and text selection. Include both badges in the
fit calculation and test typing across a compact-to-wide transition.

On iOS 18.1 a zero-sized SwiftUI keyboard shortcut named Manage Libraries…
appeared as a second accessibility button with an infinite origin, even
with accessibilityHidden on the button and its stack. Register the keys
on the window's root controller instead. Check that the phone exposes no
such button before the menu opens and that its menu row is hittable.

### Recent and removed libraries on mobile

Keep the local catalog in registration order. Key the recent list by
library ID, resolve aliases at display time and update history only after
the database and shelf have opened successfully. A failed open must leave
the previous database and its position in history intact. The startup
default remains a separate choice.

The Mac can re-register a database through Finder. Mobile copies live
inside the sandbox, so removing a library from the list must retain its
catalog entry, files and alias. Exclude it from recents, startup and move
destinations until restored. Open a valid fallback before hiding the
active library. Test cancellation and failure as well as restoration by
opening a card saved in the original library.

### Bookshelf sidebar menu on mobile

On the Mini, a native nested menu covered the sidebar and opened a second
panel beside the first. Keep the shelf menu in one window overlay, with
the page selection above the wide and compact branches. Resolve its
position from the same usable width as the sidebar. Measure the scrolling
content and constrain its height separately from the fixed card padding
and back row. Keep the back row reachable even in very short windows.

Disabling the entire navigation stack visibly fades the shelf. Block hit
testing, accessibility and window shortcuts behind the menu instead.
Check the actual scroll viewport and row bounds in both orientations,
rotate with a submenu open, and exercise outside dismissal, import
cancellation and library switching.

On iOS 18.1 a full-window dismissal button swallowed the first quick
notebook tap after Library Tools closed. The cover was hittable and the
navigation path stayed empty. Changing the link to a button or keeping
file commands active did not help. Both a UIKit control and the Mac's
tap gesture passed the same immediate sequence. Keep the tap gesture
and test it without a second tap or a delay. For comparison, the
[SwiftUITouchHandling sample](https://github.com/steipete/SwiftUITouchHandling)
illustrates why checking transparency alone cannot verify event delivery.

Register Escape while the card owns the window and restore file commands
on dismissal. XCTest's typeKey(.escape) left the menu visible on the
18.1 simulator. Sending Escape directly to Simulator closed it. Verify
the registered action in a hosted UIKit window as for map selection.

### Keep bookshelf actions anchored to the visible control

The Mac folder popover lived in a separate window and disappeared from
the shelf window capture. Present folder and book actions through the
same in-window overlay. On mobile, attach the anchor to the 16-point
ellipsis before adding its 44-point hit area. Anchoring to the outer
frame and adding desktop separator padding pushed the seven-row menu
over the ellipsis in iPad mini landscape. Allow long destination lists
to scroll on the roomier side and remeasure after rotation and keyboard
changes. Check both the arrow gap and the complete row frames.

A folder's displayed count includes immediate subfolders. Determine
Add to Study availability from the books reachable below it, guarding
against cyclic legacy parents. Use the same hierarchy when validating
a move in the transaction. Keep the source shelf open for moves from
a cover or a selection and navigate out when moving the open folder.

### Compact library navigation at large text sizes

Scaling each bottom caption independently with a 75% minimum still
truncated Document and Reference at accessibility XL. Size all four
labels together using the widest bold caption. Include Search when
dividing the available width, leave a gap between neighboring labels
and offer the iOS Large Content Viewer. Keep the Mac sidebar at its
original dimensions when the window is wide again.

XCTest can read the whole accessibility label while visible text ends
in an ellipsis. Compare screenshots at accessibility sizes as well as
checking button frames and selection across rotation.

### Empty document shelves and folder navigation

Render the empty state in the shelf scroll view. An overlay can leave
the last action unreachable with a short window or large text. Measure
the complete button row at the current text size before stacking it.
Keep the drop target on the enclosing shelf so dropping the first book
still works. Use the same resolved folder parent for both the Back
label and navigation, including repaired legacy folder hierarchies.

Keep a search with no results separate from an empty folder. Check
that clearing the query restores the previous selection and that
cancelling the file picker leaves the current folder open.

### Keep shelf naming consistent through rotation

Use the shared ShelfNameSheet for document and folder names. Capture
the item or parent at presentation, keep a single draft and field, and
select its initial value once. On iOS shorten vertical gaps when the
keyboard leaves little room. Recreating the field or reselecting its
contents during a size change can replace the draft on the next keystroke.

XCTest can type into a focused field while the keyboard frame is outside
the window. Check screenshots with the software keyboard visible and
type through portrait and landscape. Verify the result
by reopening after Cancel and checking the trimmed title after Return.
On the Mini, Cancel can become hittable before the keyboard moves
the dialog. Wait for its frame to settle and verify the title field
disappears before tapping a book behind the dialog.

### Document shelf artwork and touch targets

The Word sample imports asynchronously. A successful UI test launch
can still show a disabled shelf with “Copying…” while the document
renders. Wait for the book to become hittable before opening it, then
wait for the document toolbar before measuring the contents panel.

An adaptive grid column can be wider than the cover. Center the 148-point
card in its column on both platforms. Give the mobile ellipsis its own
44-point square below the title, with the visible glyph inset 4 points
from the trailing edge and 6 from the top. Subtract the extra invisible
height from the grid gap and bottom padding. Check the anchor against the
glyph center. A measured 44-point row can round to 43.99999999999994.
The physical iPhone 15 Pro Max also reports this value in the saved PDF
note menu. Allow 0.001 point of rounding in minimum-height assertions
for these accessibility frames. Keep the layout minimum at 44 points
and verify each row stays inside its menu.

Keep the thumbnail task on a stable parent, tie the image to its actual
source URL, and bound the decoded cache by byte cost. For video use the
preferred track transform and try the start if the one-second frame fails.
Only cache successful decodes. Check the actual color pattern on a video
cover after selection and rotation. Wait for the new window orientation
and a hittable toolbar before tapping. The simulator can report the new
orientation while its screenshot still shows the previous layout.

### Study shelf selection and notebook deletion

Keep selected notebook IDs independent of the visible results. Select All
and Deselect All apply to those results, while confirmation includes hidden
selections and the total number of cards. Freeze the selection at confirmation.
Check the title, modification time and card count inside one immediate
transaction before each deletion. A failure on the second notebook must
restore the first notebook's cards, text index, reviews and deck entries.
Deleting a notebook must never remove the underlying document or bookmarks.

On iPad, another window may still own an unsaved draft. Track live reader
owners weakly at the library level. A sheet or navigation push can hide a
reader without closing it. Exercise deletion after returning to the shelf
as well as with two live readers for the same notebook.

Enumerating weak NSMapTable keys through allObjects can keep the pages
alive through the next deletion check. Use native weak references and
read only the live registrations' topic IDs. Regression-test the retry
immediately after releasing the last reader, without a delay or run-loop
turn that would mask a temporary retain.

### Notebook previews after backup repair

The Mac backup loader can repair a notebook before the shelf renders.
Test with an explicit shortened book ID pointing to one PDF and a notebook
title matching a different PDF. Verify the stored tab list as well as the
thumbnail pixels and the reader's tab. Repeat synchronization. Once repair
expands a partial ID, a shared document alone must never identify an empty
notebook as a duplicate of a populated one.

Use the same document index for shelf and reader. Give an exact book ID
priority over a longer ID with that prefix. Ignore empty IDs and empty
title fragments. Respect explicit exclusions at every fallback, including
card sources and filenames. Resolve visible previews away from the render
pass without probing network paths. Retrieve only grouped book IDs for
card fallback and keep their order stable across repairs.

### Review deck membership and selection

Bind each review tag to a deck ID in its own library. Compare normalized
tags before each upsert, even if the new list is empty. Skipping empty
lists misses removal of the last tag. Unchanged tags must respect manual
deck edits. Remove only the corresponding deck membership and preserve
the card’s review record even when no decks remain. Use a savepoint for
the card write and both membership changes inside editor and import
transactions. History replay must restore added and removed memberships
with their timestamps without firing the rules again. During library
moves, copy the existing schedule before enrolling the card so a fresh
due date cannot replace the original progress.

Explicit removal from an active tag deck also clears the matching card
tag. Look up the rule by deck ID and update the tag list only if a
membership was actually deleted. Keep the batch in one savepoint.
Card edits and history replay already supply their own tags, so use
the membership-only delete there. Deck deletion and paused rules must
leave the source tags alone.

Read custom deck metadata and review counts in the same transaction.
Adding a card advances the deck timestamp. A copy from before the add is
stale even if its name has not changed. Refresh that snapshot before a
later deletion. Compare original membership as well as metadata when
saving an editor, since removing a card can leave the timestamp unchanged.

Only custom deck IDs participate in selection. A notebook may share an
ID with a materialized deck, and deleting that deck can reveal the
notebook again. Delete only the deck and its memberships, preserving
the source cards and schedules. Verify rollback with a valid first
deck and a stale second deck. Include empty decks in the Custom filter
and keep them out of the normal review queue.

Exercise grid and list with the same query and sort. Rotate while the
filter is open, and confirm the panel stays in bounds and hidden
selections are included in the confirmation before deletion.

### Practice from the Review shelf

Choose the queue from live membership and due dates when opening a
shelf item. The displayed count may already be stale. Use all eligible
members in their original order only if none are due. An empty result
after a concurrent deletion must never fall through to the last open
notebook. Keep deck and notebook queries separate even for equal IDs.

Opening a nonempty shelf session updates Recent. Only a grade changes
the card schedule. Check that undo restores the schedule and the visit
at session start. Keep Study schedule, notebook review and the deck
editor's due-only action on the scheduled path. Test both entry points
with the same already-graded card.

### Flashcard review layout and touch bounds

Compare the Mac sheet and the iPad sheet at the same point scale.
Cropping the iPad capture to the centered sheet makes the header,
question, answer and grade centers easy to compare. Verify the sheet
itself remains 680 × 560 through reveal, preview and return on a wide
iPad. Allow the system sheet to adapt to narrower windows.

Keep the compact grade label inside a larger touch target. The interval
and the label belong to one button. Measure both at the current Dynamic
Type size before choosing four, two or one columns. Rotate with an
answer revealed and check that the row expands again when space returns.
Keep the regular Mac button centers 112 points apart and check actual
touch frames for overlap and clipping.

### Fitting branches next to the notebook divider

In landscape, fitting a branch above the overview can move its parent
under the divider. Check individual projected cards both before and
after the corner adjustment. Preserve the Mac fit when the handle is
over empty paper. Use the full collapse and resize hit area in canvas
coordinates, including the tab and toolbar offsets. Keep the drag
preview separate so moving it never triggers a map layout.

Check both pane orders with a parent and child on the lower row,
then drag the child and undo. A hittable card center alone can miss
a covered title or a blocked insertion edge.

### Selected card actions next to the overview

A tree frame includes space for connectors and estimates text height.
In a landscape phone split this overestimated the selected surface by
about 16 points. Measure the rendered card with its dock before the tree
frame is applied. Project that surface and the floating toolbar into the
same viewport as the overview. Keep the tree layout independent of this
measurement, and keep scroll observations inside the overlays.
For search, keep the full slot for deciding whether to show a preview,
then use the measured surface when aligning the result after typing.
Otherwise the match can move under the toolbar as the keyboard closes.

Exercise both tree and freeform selection explicitly. The layout choice
can survive a test launch. Check the Link and Branch Style hit regions,
the zoom buttons and the layer picker. Panning and clearing a selection
must preserve the new viewport. A temporary overview collapse must not
overwrite an explicit close.

External note links and Open in Main MindMap select the target with
its action row and floating toolbar, as a Mac card click does. Set their
owner after locating the layer, since switching layers clears the old
controls. A Review jump can still select without actions. A PDF tap
keeps the card row with the floating toolbar on the PDF side. Test each
route separately, including a repeated link into a folded child map.
On a Review jump to a saved PDF highlight, measure the union of the
card button and dock to check vertical centering. XCTest reports the
dock separately, so using only the body shifts the midpoint by 22 pt
at 100% zoom.

Use the highlighted surface for overview collisions even when the
action row is hidden. Key its measured height by both card and dock
state so search cannot align to an older, shorter preview.

Check a tall image at 100% zoom in a stacked phone split. When only
one row fits above the card, reserve a layer button beside the toolbar
and measure the same toolbar for overview collisions. Pass only the
compact state to the layer overlay. Keep the scroll offset out of the
reader and let the full map name return as space increases.

The first card is a navigation fallback, never an implied
selection. Observing the fallback instead of the optional selection missed
the transition from no selection to the first card. At 100% zoom the
iPad showed only half that card after a PDF jump. Verify the full surface
is inside the pane as well as clear of the overview. Check the same
imported image in a stacked phone split and a wide tablet split.
Revealing a PDF that is already on screen should leave both panes visible.
Test an explicit split separately from map-only mode.

Use an explicit focus request for saved PDF jumps, including repeated
visits. A blanket recenter on selection moved the toolbar over Zoom after
a direct tap in a short landscape split. Like the Mac, show the card row
under the note while the floating controls stay with the PDF. Check both
the selected image and its row against the overview. A short branch in a
tall pane cannot reach the overview even at the end of the scroll range,
so verify that the full panel stays open there.

### Large notebooks in mobile split view

Use a long PDF with hundreds of sibling cards for reader and shelf
regressions. Prefer an isolated copy of a real notebook for timing.
The two-page interaction fixture cannot expose the cost of a full map.
Compare the same book, initial viewport and orientation before and after.
Time selection as well as opening, and separate XCTest overhead from
app-only measurements. Keep personal PDFs and catalogs outside Git.

SwiftUI evaluates accessibility actions for mounted card views. A CPU
sample during split opening found BranchDragSource sorting the same
sibling group per card. Compute previous and next IDs once per group.
Keep every frame for layout and navigation, with buffered card views
around the viewport. Retain selection and inline editors outside the
buffer. Multi-selection and accessibility use the full set of cards.

On a physical iPhone 15 Pro Max with build 463 and a 563-card notebook,
Instruments flagged main-thread stalls of about 1.5 seconds on split
reopen and 1.6 seconds on rotation. Limiting visible card views still
leaves `Study.body` rebuilding `MobileMapLayout` for the whole unfolded
tree. Most samples in those stalls ran through `TreeLayout.measureTextHeight`.
Profile text measurement during reopen, rotation and selection with the
same long excerpts. Check the Hangs track alongside XCTest timings.
A passing interaction test can still include long UI stalls.

### Page counts in MarginNote packages

Some packages supply a ZBOOKCONFIG row without a page count. The last
ZENDPAGE only identifies the last annotated page. Read the physical count
from an available imported PDF before considering native metadata or the
annotation estimate. Keep in-place backup discovery lightweight. Test an
unannotated tail and a missing file. A matching cloud checksum proves
file integrity even when an older catalog has the wrong count.

## Selective OpenCloud sync

- A connection profile contains a reusable app token. Export only the
  saved account through the encrypted file format. Keep the transfer
  password, writer identity, library bindings and subscriptions out of
  the file. Bound file reads and validate before replacing the form draft.
  Legacy JSON imports still need explicit review and Connect. Never
  retry a failed encrypted import as plaintext.

- On macOS, a checkpointed WAL database without sidecars returned
  SQLITE_CANTOPEN on the first read through SQLITE_OPEN_READONLY. For
  a closed upload source, check both WAL header bytes and the absence
  of journal, WAL and shared-memory files before using an immutable
  file URI. Preserve that choice for nested read snapshots. Never
  ignore a live WAL. Recheck the source revision before publishing.

- A normal sync recursively expands subscriptions. Calling it once per
  upload batch revisits earlier books and can include a missing child.
  Seed from an explicit dependency-ordered catalog with a read-only SQLite
  connection. Use the app's CloudBinding and writer UUID. Save pending
  Automerge operations before publication and mark a batch verified only
  after reading back the writer catalog. A listed object can be an orphan
  from a failed PUT, so verify it before reusing it in a new upload.
- Keep book and media bytes file-backed through hashing, upload, read-back
  and installation. Remove verification files immediately and retain staged
  downloads through the apply transaction. Cache local file stamps only in
  merge bases. Recapture installed stamps after download and bypass the
  cache for destructive verification. Keep the panel's progress slot at
  a stable height and coalesce updates before publishing to SwiftUI.

- A DAV response can include owner hrefs and multiple property statuses.
  Request `resourcetype`, pair it with the direct response href and split
  the encoded path before decoding a single child. A collection may lack
  a trailing slash. Never feed collection names to the object catalog.
- A new sync writes `subscriptions.json` even with no selections. Resolve
  the binding before creating an engine. Only an existing local root state
  permits automatic legacy binding. Keep the database identity stable
  across alias changes and scope both the transport and merge bases to
  the chosen folder. Compare managed bibliography URLs by path because
  every space uses the same filename.
- A UI-test wrapper can remember a personal startup library even when the
  built-in catalog is available. Check its defaults before launch and use
  the built-in testing snapshot for automated layout checks.

- Write changed `card.<UUID>.title` fields as JSON bytes in one Automerge
  register assignment. Continue reading legacy Text values without
  rewriting untouched cards. Test both peer orders and verify the
  alternative with `getAllAt` after another save. Notes, highlights and
  other titles still use text operations.
- Test overlapping replacements as well as concurrent insertions. Two
  offline devices replaced the same phrase in one title. Automerge
  `updateText` combined parts of both replacements into a malformed word
  that all three devices stored identically. Check the saved title
  against each intended wording separately from checking sync digests.
  Start with a shared revision, verify distinct offline saves, then
  reconnect and check a third device. Restore the original title and
  verify it against the pre-test copy on every device.
- On OpenCloud 9.3 with CIFS blob storage, an immediate GET after PUT
  could return 425. An existing object also accepted an overwrite with
  If-None-Match set to *. Use immutable digest names, independent writer
  catalogs, bounded transient retries and read-back verification before
  acknowledging a change. Keep the same Automerge operations on retry.
- A local folder can be missing when downloading just one book.
  Compare edits against the local projection. Retain the cloud parent
  and absent child links across eviction, reselection and a fresh third
  device. Verify pending edits and shared card dependencies before removal.
- A database transaction cannot nest another BEGIN. Inside the sync
  transaction use the existing card and link queries directly. Check
  the captured state again before applying changes from the network.
- macOS may block an app's local network connection even when a Swift
  command-line test succeeds. Include the usage description before
  signing and check the actual app. Keep connection files outside Git.
- In the SwiftUI item panel, put the detail and navigation button in an
  explicit vertical stack inside ScrollView. They overlapped on iPhone
  with separate child views. Check the centered cloud and neighboring
  actions in portrait and landscape.

### Long notebooks and live readers

- Reuse measured heights across selection, pan and pane changes. Key by
  card identity and validate the width and rendering inputs, since merged
  text can change without a new ID or timestamp. Keep rich table rendering
  on the main thread. Time the first open and a repeat with the full PDF.
- A footer that appears on selection resizes the scroll viewport. Keep
  actions on the card and project a full-size row when zoomed out. Check
  the canvas frame before and after a tap. Allow selection feedback to
  render before asking PDFKit to jump.
- Distinguish an unopened notebook from a loaded empty one. Only collect
  card selection anchors while selecting a group. Bound offscreen work in
  map points so zooming out does not multiply the extra rows and columns.
- Refit the PDF on committed divider width changes, preserve the reading
  point across rotation, and coalesce page updates during fast scrolling.
- The shelf disappears when a reader is pushed. Own the sync controller
  above navigation, refresh changed notebooks through the reader's existing
  draft-preserving path, and skip card replacement for viewport-only changes.
  Background refresh is opportunistic. Verify sync receipts while still
  reading and separately after leaving the app.

### Measuring the first visible card response on iOS

- A SwiftUI tap can wait for release and a possible second tap on the
  title. Draw a temporary outline on touch-down in the enclosing scroll
  view, using the same scaled frames as the map. Leave tap arbitration to
  SwiftUI and clear the outline on movement, cancellation or selection.
- Measure presentation separately from the XCTest idle wait. Check each
  sampled touch against the final selected card on a full notebook,
  including at low zoom. Allow for fractional points in layer coordinates.

### Card controls and linked PDF navigation

- Profile the time after release separately from touch-down feedback. Title
  taps can spend several hundred milliseconds waiting for a second tap.
  Keep the title under the finger for editing while showing actions and
  the linked passage. Preserve the title view's identity when adding a dock.
- In a continuous PDF, visiting the page and then the rectangle can lay out
  and fetch annotations twice. Convert the line through PDFView into the
  enclosing scroll view and keep PDFKit navigation for single-page mode
  and views without valid layout. Verify the highlighted text and history.
- Reuse the layout only for identical content, fold/search state, freeform
  mode and inline dock dimensions. Zoomed-out projected controls can move
  without changing the graph. Avoid recentering work on the first frame.

### First frame of a linked card tap

- A fast PDFKit scroll submission can still appear late when the same
  transaction rebuilds the entire SwiftUI map. Observe the incoming card
  in the action overlay alone. Keep history and the reading position
  current while coalescing their SwiftUI notifications for that frame.
- Finish an in-flight selection before a second tap, edit, toolbar action
  or suspension. Preserve a newer selection made in the PDF or by keyboard.
  Test first taps and repeats at several scales with the full notebook.
  Check the actual toolbar, viewport and final card separately.

### Measure PDF highlight taps separately from map taps

- Start at the touch-ended event timestamp. PDFSurface.Coordinator used
  to make every tap wait for a possible double tap. In a timed release copy
  of build 469, the action arrived 354–378 ms after release across 26
  iPhone and iPad taps. Choosing the note then took at most 3 ms.
- A selected ID can precede a visible card by hundreds of milliseconds.
  At 35% and 87% zoom on the full notebook the selected surface reached
  the pane in 479–684 ms from release. Sample its presentation layer
  inside the map scroll view and verify the expected card independently.
  Include already visible cards, distant cards and taps clear of the
  page badge. Preserve PDF double-tap zoom and overlapping-note cycling
  when changing gesture priority.

- Only require double-tap failure away from saved highlights. On a note,
  act on the first release. Giving PDFKit the second touch can bring
  up its word menu without zooming. Give the saved passage a dedicated
  double tap that zooms the PDF scroll view. The single-tap recognizer
  may receive only the first touch. Give zoom priority over competing
  double taps and presses that require a preceding tap. Check the text
  width or scale in both directions on a device. Finish pending selection
  before looking up the next passage so independent taps cycle from the
  right card.
- Use the installed paper's scaled frame and convert through the actual
  scroll view to account for centering padding. Draw the selected card
  on the same paper. Check the document and selection before applying
  the reader actions. Fall back to revealing ancestors and laying
  out the target when the current paper has no frame for it.
- In a timed release copy of build 470, all 33 checked selections landed
  inside the pane in 18–56 ms from release at 35% and 87% map zoom on
  the iPhone and iPad. Thirty started offscreen. These times cover the
  first selected surface, excluding later row and toolbar layout. Verify
  the page field and keyboard are gone before tapping the PDF on iPad.

### PDF highlight navigation with all visible cards

- A temporary selected surface hides the cost of mounting the interactive
  rows. At low map zoom the first selected surface can appear in under
  60 ms while the surrounding rows and controls take over 400 ms. Check
  the selected row, every intersecting frame, the map action row and the
  saved PDF controls on the same display refresh. Verify the final card
  identity and the passage separately, including repeated overlap taps.
- Prepare bounded neighborhoods from visible PDF anchors after scrolling
  settles. Check coverage against the installed frames at tap time. A
  prepared target alone cannot guarantee that its neighbors are ready.
  Apply selection to the actual rows. Keep the action row on the same
  paper coordinates and update the passage handles and commands together.
  Finish any pending reader selection before another gesture or command.
- Reuse inactive rows only for the same layout snapshot, with current
  action handlers. Inline docks can shift the tree and need a fresh
  centering pass. Only reuse saved PDF commands whose visual inputs still
  match and whose callbacks read the current target. Emphasis commands
  capture their own mark.
- A PDF action row inserted into a tall card can land below the pane
  at 104% zoom. Project that row at screen scale for PDF jumps, reserving
  room for zoom controls. Compare a tall passage with a short one and
  verify the action row actually appears on screen.
- Scale the entire lower action row with the selected card. Reuse the
  Mac's 220 × 27 canvas layout. A fixed screen-height target or a horizontal
  scroll view hides most icons at 35% even if the outer width is correct.
  Check the 77 × 9.45 point row and all seven icon centers at that zoom.
  Inline rows inherit the canvas transform. For a PDF jump, apply the
  same transform once to the overlay and use its scaled bounds for layout.
- On a physical iPhone a scaled SwiftUI button could report a valid hit
  point at 35% and 42% while tapping Add Comment left the editor closed.
  Test opening and cancelling the editor on the 441-page notebook. Give
  each icon its slice of the row, including half the gap on either side.
  Filter taps on the enclosing scroll view using the row’s local bounds
  before a neighboring card can take the touch. On projected rows the
  recognizer belongs to the overlay itself. Keep each icon accessible.
- Check the Drag and Select frames as well as the zoom row in a phone
  split. Prefer moving the row above those controls to preserve the card's
  horizontal alignment. Move it beside them when vertical space runs out.
- In the instrumented build 471 release, all 43 independent taps on
  settled pages of How to Read a Book completed in 28–78 ms across the
  iPhone and iPad at 35%, 87% and 104%. All of these destinations were
  prepared. Check cold and folded destinations separately.

### PDF highlight taps immediately after scrolling

- XCTest waits for idle between gestures. That can give the reader's
  240 ms preparation timer time to mount every destination. Record the
  last actual PDF offset change, the mounted rows at touch-down, and the
  lift timestamp. A row mounted during a touch is different from one
  that was already present before it began.
- A single wide map viewport can expose dozens of missing cards. Avoid
  mounting a whole neighborhood in one SwiftUI update on the tap path.
  Keep the selected row interactive and use paper coordinates for short-
  lived drawings of plain neighbors only. Never replace link, fold, media
  or accessibility controls with images. Check the saved PDF toolbar
  on the same display refresh as the map, even when the map appears first.
- Give each touch its own cancellable drawing work and results. Publishing
  a finished image through the main actor can strand it behind PDF layout,
  forcing a second draw during selection. Discard predictions on a change
  of scale or projection. Never let prediction commit a selection or
  advance the overlap cycle.

### Editing during a PDF jump

- A rendered excerpt under a noninteractive geometry probe cannot receive
  title taps or provide a branch drag. Install its control in the scroll
  view's content coordinates and use the actual measured header boundary.
  Keep the same map drag session and current reader callbacks as other rows.
- On the first frame that shows both toolbars, check the visible portion
  of each native neighbor through the scroll view's hit test. Verify the
  control has live selection, title and drag handlers. A card center may
  lie behind the overview or an action row, which should keep precedence.
- A display-link callback can remove a control between the first and
  second title taps or during a drag lift. Let UIKit finish the gesture
  before replacing the control. Remove scroll-owned controls when the
  paper leaves the window or its layout snapshot changes.

### Inline titles on a virtualized map

- At low zoom, the title double tap can succeed while the field vanishes
  before it accepts input. On the large notebook, traces showed two field
  instances and a disappearance commit during the same edit. Keep one
  editor keyed by card ID outside the changing set of mounted rows. Use
  the card's map frame and keep the dock and height measurements attached.
- Exercise a title twice, first on an unselected card and again after
  canceling. Verify the field's value and continued focus after the keyboard
  moves the map. Check the first tap's selection separately on a device.

### Atomic titles and Romantic Note vaults

- A disappearing title field may already have lost its first responder to
  another card. Validate its own draft on disappearance, cancel invalid
  edits, and keep invalid Return submissions in the active field. Validate
  new titles before recording history. Undo must still restore a legacy
  title. An empty title is allowed only for an excerpt or media card.
- On macOS the vertical SwiftUI field submitted Shift-Return and selected
  the whole draft after an invalid Return. Intercept Return locally while
  focused, leave marked IME text alone, and insert a newline through the
  field editor at its selection for Shift-Return. Remove the event monitor
  when the editor disappears.
- Adding a counter to the fitted iPad form pushed the bottom of Delete
  outside its 520-point viewport. Reserve space for the validation lines
  in the shared sheet size and check the full button frame after rotation.
- FileManager can enumerate a /var vault under /private/var. Resolve both
  the root and the entries before testing containment. Check symlinks
  before resolving them and keep image references inside the vault.
- A target may be imported after its source or converted from fleeting.
  Store extracted references in the note transaction and resolve their
  visibility against the current kinds when reading. Keep substring and
  regex search semantics when using FTS to narrow candidates.
- Opening a live fixture through Database(url:) migrates it. Use a
  read-only SQLite backup into an in-memory database for migration,
  layout and catalog tests against existing libraries.

### Notes workspace and capture

- **Trap** — A single list refresh held up a saved quick note behind
  decoding almost 14,000 reading excerpts. Publish Quick Notes first,
  insert a capture directly and page the excerpts on a read snapshot.
  Sort ties by ID and page by SQL rows consumed, including rows rejected
  by the excerpt predicate after decoding.
- **Rule** — Keep a draft separate from the observed list and tied to
  the active library. Reuse it when switching between a navigation stack
  and a split editor. A conversion changes only the draft until the
  abstract passes validation. Cancel stale search publications on every
  query or scope change.
- **Trap** — On a populated iPhone shelf an extra toolbar action moved
  Quick Fleeting Capture into More. Reserve 44 points for each bottom
  utility and measure all five captions in their actual slots, including
  the selected weight. Check the application tree and screenshots after
  rotating with an editor open.
- **Trap** — Cancelling the publisher alone leaves a detached excerpt
  query running. A read snapshot on a rollback-journal network volume
  can block the next capture until SQLite's busy timeout. Cancel the
  actual worker before writing and check cancellation during SQLite
  execution only on the snapshot's private connection. Resume the page
  after the write. Leave the shared writer and archive readers alone.
- **Trap** — The iPhone list behind a pushed editor can keep its old
  width through rotation. Observe the visible destination's usable
  width too. Pop the compact presentation when the sidebar and split
  fit again, retaining the draft. Assert both the list button and the
  edited text after rotation, since an editor-only test passed with
  the list still hidden.

### Moving between Study, Notes and Reference

- **Trap** — On iPhone, a pushed compact note editor remained above
  Reference after a citation tap. A reader opened with a local Boolean
  destination also remained above Notes after clearing the shelf path.
  Keep the compact editor inside the Notes tab. Reset the owning shelf
  stack when leaving a presented reader, keeping the draft outside it.
  Exercise both directions from a bookshelf book and a bibliography.
- **Rule** — Read related notes on cancellable snapshots keyed by the
  library and citation or card. Keep these reads off card selection.
  The note saver owns the immediate transaction. Recheck the stored
  excerpt inside that transaction before copying the abstract and only
  notify open readers after commit. Test rollback with a late link error.
- **Rule** — Route secondary clicks once at the Mac canvas, converting
  the window point to the map viewport before hit testing. Keep the
  menu outside scaled card content, let short menus scroll, and pass
  scroll events to the open menu instead of panning the paper.

### Offline Notes graph and vault sync

- **Trap** — SwiftPM's generated resource accessor can fall back to an
  absolute build path. Copy the core bundle into Contents/Resources before
  signing, prefer that copy, and check the running web area's file URL.
  In Xcode, copy ZettelGraph as a folder in the app target.
- **Rule** — Wait for finite coordinates before fitting a graph. A canvas
  and correct counts alone do not prove that any pixels were drawn.
  Resolve quick pointer taps independently of the last hover frame and
  dispose Three.js controls, renderer and context on mode changes.
- **Rule** — Distinguish an empty subscribed vault with a merge base
  from a first download. The former must publish final-row deletions.
  Reuse the sync transaction when writing notes and deriving links.
  Delete only removed rows so surviving notes keep their Org baselines.
  Merge bodies and excerpts as Text and assign atomic titles as registers.

### Org-roam Zettel mirrors

- The v19 note foreign key cascades through sync state on note, project
  and cloud deletions. Preserve a deletion baseline before the cascade.
  A missing file is evidence of deletion only after a complete inventory
  of the same mirror. A replaced directory needs a new baseline.
- Match files by file-level UUID before processing missing paths. Do not
  delete the database note when the tracked path has a malformed header.
  A recovered note can reuse its own reserved filename. Recheck file
  bytes under coordination and keep file operations outside SQLite writes.
- The Emacs CLI can finish before FSEvents delivers the original save.
  Refresh the active library's clean editor even when that event reports
  no change. Recheck the saved draft inside the editor write transaction
  to prevent overwriting a concurrent import. Ignore self-generated events
  at the stream and distinguish a mirror refresh from a cloud refresh.
- Emacs 27's set-visited-file-name changes buffer bookkeeping. Move the
  actual file with rename-file first. Check both the old and new paths.
  Keep bibliography ROAM_REFS off atomic notes and neutralize duplicate
  Org IDs in recovery copies.

### Mixed Notes pages and Study history

- **Trap** — Study’s unicode61 word index drops infix matches that the
  Notes regex matcher accepts. Use the trigram index for safe literal
  terms, then match the original fields on a cancellable reader. Page
  both sources in one recency order. An offset counts candidates consumed
  and belongs only to its original query and scope. Keep a single SQLite
  statement open for a page. Reissuing OFFSET after each rejected batch
  repeatedly reads the same prefix, especially costly on network volumes.
- **Rule** — A Study row uses a Zettel-shaped draft for display. Keep
  its source identity separate from a distilled note. Read both sides of
  each edit inside one immediate transaction. Deck membership cascades on
  deletion, while review items, card links and child pointers need explicit
  handling. Replay the saved rows without re-running tag assignment and
  advance history only after commit.
- **Trap** — A simultaneous iOS long press can still dispatch the row
  button on release. Suppress opening while its context menu is active.
  Test that the editor stayed closed because both the menu and editor
  have a Delete Study Card button.
- **Trap** — The reader tooltip container can be just the height of its
  toolbar. Clamp those labels vertically in window coordinates so they
  still paint below the scrolling strip. Full-height containers can flip
  bottom controls above the button in local coordinates.

### One-way Org-roam vault imports

- **Trap** — Exported literature headings can repeat a Study UUID in a
  property URL, or have only the URL. Counting every app URL as an Org
  link inflated the link report. Inventory Org ID references separately
  from drawer metadata. Resolve card identity before creating notes, and
  reconcile stored targets in the same transaction as the import.
- **Rule** — Preserve saved reference choices. A course can span many
  notebooks, while one bibliography path and key can select only one.
  Use the most exact child matches, breaking ties in source order.
- **Trap** — URLs from a temporary vault can differ by the /private
  prefix. Resolve both paths before dropping root components, including
  when deciding a note's kind. Check media fixtures on iOS as well as Mac.
  A corrupt PNG checksum passed the Mac byte-storage path but failed
  when UIKit decoded and re-encoded the image.
- **Trap** — The Mac picker ignored actions when the window was visible
  but had no key status. Fall back to the main or visible document window.
  Import commits post from a worker. In a MainActor Combine subscription
  receive on the main queue before the first actor-isolated closure,
  including filters. A switch after the filter crashed the app after the
  successful commit. Verify the summary appears in the same app process.
- **Test results** — A passing simulator run can leave only Staging in
  its result bundle after a mkstemp error. Use a fresh explicit
  `-resultBundlePath` and verify attachment export before visual review.

### Hover hints and accessible names

- **Trap** — Combining a custom hover label with SwiftUI help can show
  another native tooltip outside the window. A control's VoiceOver name
  also survives when its visible title collapses to an icon.
- **Rule** — Give every icon-only control a short action name and include
  its actual shortcut. Use appTooltip for a named icon and hoverHint for
  additional information when the accessible name is already set.
  Keep full text labels, tabs, mode pills and menu rows silent unless
  there is useful extra information such as a shortcut or a consequence.
  On adaptive controls, attach the hint to the icon-only variant.
  Route hover anchors outside scroll clips, size the label to the available
  bounds and clamp on both axes. A short reader strip needs the window's
  height. A windowless rendering test needs space for the adjacent row.

### Editorial Notes and citation locations

- **Trap** — A fixed excerpt viewport hides long passages. A second
  scrollable editor inside the note also intercepts scrolling. Use one
  scrolling column, let the quote grow vertically and measure prose at
  the actual column width. Keep metadata with its quote, put tools in
  the header or a height-limited in-window menu and keep tags below prose.
  Preserve the same draft across compact and wide presentations.
- **Rule** — Resolve link labels and source titles on cancellable read
  snapshots. Move through the loaded list in display order and let the
  window's text responder handle arrows while editing. Include the source
  name in the citation chip's accessible action so it stays distinct from
  the menu command that jumps to the same card.
- **Trap** — A printed page number may differ from the PDF index or the
  media timestamp. Store an optional citation label independently of
  those anchors. Clearing the label restores the source location. Include
  the override in card history and distillation. Card decoding uses the
  order of columns in cards.* so migration fixtures must drop all newer
  columns before replaying older migrations.

### MarginNote `ZMEDIA` `NSMutableData` image archives

- **Trap** — `NSKeyedArchiver` stores immutable `NSData` directly as a
  `Data` entry inside `$objects`, whereas `NSMutableData` is archived as
  a dictionary entry `{"NS.data": <Data>, "$class": ...}` inside
  `$objects`. Checking only `obj as? Data` misses `NSMutableData` blobs
  (1,173 of 1,833 `ZMEDIA` images in personal `main`), causing both
  missing excerpt images in the reader and `CloudLibrary.capture`
  failures (`"A notebook image is missing."`).
- **Rule** — In `MediaStorage.extractImageData(from:)`, inspect both
  direct `Data` objects and dictionary values (`dict["NS.data"]` first,
  then other `Data` values) inside `$objects`.

### OpenCloud multi-GB blob post-processing (HTTP 425) and zero-disk verification

- **Trap** — After a multi-GB `PUT` (e.g. 1.8–2.7 GiB lecture videos),
  OpenCloud performs asynchronous CIFS post-processing and returns
  `HTTP 425 Too Early` on immediate read-back `GET` for tens of seconds,
  exceeding a short 6-retry (~9.45 s) loop. Downloading multi-GB blobs to
  `/tmp` during `verifyDigest` also spikes local disk usage by gigabytes.
- **Rule** — Give `HTTP 425` an extended capped retry window (up to 120
  attempts capped at 3 s) in `OpenCloud`, and stream read-back SHA-256
  verification directly through `URLSessionDataDelegate` without writing
  temporary files to disk.

### Graph search and Study links

- Apply kind filters before counting degree or hiding orphans. Search
  changes emphasis on the current graph. Rebuilding its force simulation
  at each keystroke moves the targets. Keep immutable ID endpoints apart
  from the node objects mutated by the two rendering engines.
- Return can reach WebKit before a force tick assigns coordinates. A
  missing x makes centerAt a getter and breaks the following zoom call.
  Seed 2D nodes in stable order and wait for finite coordinates before
  focusing. Measure the preview inside the canvas after layout. In a
  short landscape window place it beside the node to preserve double tap.
- The graph and the workspace can both expose a Permanent button in
  XCTest. Give graph filters distinct identifiers and hide the covered
  workspace. Route the existing Notes Find command to the visible field.
- A Study card owns its outgoing Zettel references in notes or excerpt
  text. Search both FTS columns, then parse the actual tokens in a read
  snapshot. Resolve titles before trimming snippets. Keep these links
  out of the MindMap's derived card-to-card layout edges.
- Undo in Study can leave the retained Notes editor showing an old
  link. On return, reload the saved card and its source metadata with
  the list snapshot. Only replace a still-selected, clean draft.

### Notes previews, keyboard focus and bounded menus

- Resolve complete Org links before limiting a list preview. A prefix of
  the source can cut through a UUID. Prefer the explicit label, then the
  linked note or Study title, and use a short fallback for missing targets.
  Render media as an indicator and keep the source unchanged for editing.
  Build the sparse preview dictionary in the same cancellable read snapshot
  as the page or search results. Key by the full list item ID and reuse the
  result for accessibility. A linked capture needs only its own preview.
  Reloading the first page would discard previously loaded excerpts.
- Scope Command-number bindings to the visible workspace. Shelves select
  tabs and readers retain the layout shortcuts. Keep Escape local to the
  active window and respect marked text. On iOS route the visible Notes
  overlay to the window's existing menu handler. Test the registered
  Escape action in UIKit and Command-period in XCUI. On iOS 18.1 a
  synthetic Escape can leave the menu open despite the registered action.
- Publish the tab switcher's button anchor from the scrolling document
  strip and resolve it in the enclosing reader pane. Clamp both axes and
  scroll long document lists inside that pane. An overlay hosted inside
  the strip can be clipped to the strip's height.

### Large-library catalog, links and first map layout

- On the 18,680-card local rollback-journal snapshot, SQLite used
  a non-covering topic index and a temporary DISTINCT tree to find books.
  That visited wide card rows. Keep the nonempty book predicate aligned
  with the v23 covering index on (topic_id, book_md5, created_at). The
  timestamp covers MIN(created_at) for ordered tab repair. Pay for the index
  once during migration and keep current-schema opens read-only. Report
  migration and reopen timings separately. At built-in startup, complete
  required changes through v21, then build the index on a separate
  connection. Advance to v23 only on success. Open external databases
  and load their shelf metadata off the main actor before switching.
  Keep clean syncs usable under query_only. Even a zero-row DELETE
  requests a writer lock. Skip discovery when no folders can be scanned.
- Read exclusions and deck membership in sets, and review schedules once
  per captured notebook. The old catalog issued 533 exclusion queries.
  Count statements as well as time in memory. SQLite traces FTS5's own
  page lookups as SQL comments, so exclude those from application counts.
- The graph already restricted Study nodes to linked cards. The snapshot
  had 39 such cards among 629 nodes. Keep the trigram candidate search
  and verify the actual link syntax. Batch inspector peers and other
  labels on the same passage, preserve link order, and use the same
  cancellable read snapshot for editor and row labels. Keep a synthetic
  Study backlink workload even when a real snapshot has no such tokens.
- Only use mandatory runs from a regular expression as trigram filters.
  A simple character class can separate runs. Alternation and optional
  literals can invalidate them. Always check the original expression.
- Cold text measurement dominated a 1,011-card map. Prepare plain text
  off the UI thread with bounded concurrency, leaving rich comments and
  table layout on the caller. Compare cold and prepared frames and check
  overlap after filtering document roots. Keep byte costs on both encoded
  media and decoded images. Bound bibliography reuse by input bytes and
  check exact file content so external edits cannot reuse stale ranges.

### Org mirror identity, Study titles and selective downloads

- An explicit export can run between an Emacs rename and the watcher
  event. If the tracked path is absent, look for the file UUID before
  creating a replacement. Inventory recovery files and lock files as
  noise in the one-way importer too. A rename-only test must reuse the
  exported bytes. Re-encoding dates before SQLite has rounded them can
  turn the test into an external edit.
- Org descriptions can include a single closing bracket. Emacs inserts
  U+200B to separate adjacent closing brackets, including at the end of
  a label. Preserve the source text and remove the separator from the
  parsed label. Escape tag delimiters per tag before joining filetags.
  Promotion keeps user tags. Keep Swift and ERT sentence cases paired.
- Use the opening card to decide whether the title may stay empty.
  An edited empty string cannot distinguish an untitled excerpt from a
  named card. Replay history from the saved rows, including legacy titles.
  A saved citation override can equal the current source label. Preserve
  it on unrelated edits.
- Downloading a notebook after its vault can turn an unresolved Org ID
  into a Study target. Reconcile after applying both kinds in the same
  transaction. Check local note sources and links before evicting a
  notebook, even when the vault is unsubscribed. Keep still-referenced
  image registers in both the batch uploader and interactive sync.
  Test the batch result with a fresh peer that has no cached media.

### Recovering missing notebook images during OpenCloud sync

- A legacy image may only exist in a backup or on another device. Keep
  the raw local capture separate from its merge projection. Preserve
  the last asset field for a still-linked hash and bypass the clean
  sync shortcut so the verified bytes are installed locally. On first
  sync, inspect the merged record before deciding the image is lost.
- Block publication if a referenced image cannot be recovered. Include
  the notebook and filename in the error. The read-only batch uploader
  can verify an existing remote blob but must leave local media alone.
  Exercise both paths with an image name different from its digest.

### Filtering and previewing Notes

- Apply exact tag membership and sorting to both sources before paging
  narrow keys. Keep the same ID and source tie breakers across pages.
  Retain the selected draft while a compact screen shows its tag results.
- Resolve preview links in one cancellable read snapshot. Render a
  separate attributed value so switching modes never rewrites the source
  or its Org links. Host the tag picker above the editor scroll view so
  the keyboard and short windows can resize the available menu area.

### Scheduling notes independently of Study

- Install the review table before deferring optional indexes. v25 has
  the required schema and v26 also has all catalog and list indexes.
  Read-only snapshots from earlier versions may lack the review table.
- Use one vault field per note schedule. A rating must not dirty the
  note body, change Org timestamps or create a Study card. Compare the
  displayed schedule with the stored value inside the rating transaction
  to reject stale grades. Route jumps after sheet dismissal through the
  window that owns the same library.
- Attach the initial deck load to a stable container. A Group with
  no enrolled rows may never run its task. Verify the first enrollment
  appears on the shelf and survives a restart.

### Appearance across drawing backends
- Let the system choose appearance. Resolve the shared semantic colors in the current environment, including graph CSS, map controls and UIKit bitmap drawing. Invalidate prepared and adjacent map tiles on a style change.
- Keep PDF ink independent of the map surface. Check linear-light WCAG contrast in both schemes and inspect the isolated shelf, reader, note and action menu. Only the debug test wrapper and isolated simulator fixture honor TestAppearance.

### Quick Switcher
- Resolve library matches and their link titles in one cancellable read snapshot. Load the open bibliographies once per presentation, off the main actor, using the same active-file precedence as Open Citation.
- Scope selection to the current database and query. Never execute an old selection when Return arrives during a new search. Route notes through the existing draft guard, books through the shelf reader, and sync through the attached cloud controller.

### Project manuscripts
- Schema 27 requires the optional project outline before the first vault read. Version 28 includes the deferred indexes. Decode absent outlines from older vaults and use one membership query for counts, preview cards and export.
- Keep manuscript order and omissions on the project row. Removing an entry never deletes a source note or rewrites prose. Compare the saved project before applying a change so a stale sheet cannot replace a newer outline. Reload from a read snapshot after history replay or vault refresh.

### Help and compact reader controls
- Keep the sidebar question mark, library menu and Help command connected to the same searchable guide. Check that a real query returns a workflow on both mobile sizes.
- Reserve room for the zoom controls before placing the overview. If the preferred card toolbar top extends past the last legal origin, honor the bottom edge. Fit scrollable contents and bookmark lists to the reader pane.

### Dynamic Type and VoiceOver in shared panels

Keep the outer viewport bounded and scrollable. Give rows minimum heights so scaled text can wrap, and stack secondary labels at accessibility sizes. Use a stable action label for repeated controls such as Move Up and expose the affected title as the accessibility value. Exercise both touch and ⌘K in isolated simulator tests. In short landscape windows, scroll the shelf sidebar to reveal a control before checking its hit target and window bounds.

- In a landscape phone window, XCTest can find a guide result underneath the keyboard. Use the available height to reclaim header space, dismiss the keyboard on Search, and check result visibility after submission.

### Mobile cloud defaults and legacy retirement

Resolve a mobile default from the server’s list of named folders before starting a sync engine. An old root subscriptions file may exist without space.json. Never run that root writer while checking for main, copy root selections into main, or redirect testing. Preserve explicit named choices and keep the picker usable when main is absent. Root (Legacy) consists of direct DAV files and shares its parent with every named library. Never delete the parent folder.

### Hide the mobile status bar across every window

Use the app-wide Info.plist setting for status bar visibility so opening a full-screen editor or leaving a book cannot restore the clock. Apply the overlay preference to both window roots. Keep the reader’s page layout independent of that preference. Preserve camera, keyboard and landscape insets for interactive controls. Inspect the shelf, cloud panel and rotating library menu on both iPhone and iPad.

### Keep e-book PDFs readable while replacing an edition

The Mac library syncs the rendered PDF as well as the original e-book. Deleting the active PDF before reflow, or copying directly over it, lets a concurrent OpenCloud pass see a missing or incomplete book. Stage new conversions and cached editions beside the destination, validate the PDF, then rename it into place. Check that a failed conversion leaves the prior bytes and file stamp intact. The sync panel keeps the preceding failure visible during a retry until that pass finishes.

### Keep e-book conversion off the Mac UI thread

Sampling a 477-page EPUB showed the main thread waiting for an external converter on both open and font changes. Serialize editions on the reader actor and check cancellation before publishing. Select the book before loading so navigation still targets it, and use the latest reading position when a reflow completes. A managed PDF with matching document hash, path and layout can open without probing the original network volume. Test offline reopening and profile first open, scrolling, reflow and reopening with an isolated copy.

### Source-only EPUB downloads on iOS
A cloud book can be an EPUB archive itself or a rendered PDF plus an original. Preserve the primary asset and its suffix when syncing. Render source-only archives on first read into a separate local PDF, recheck the active document before publishing, and recognize older ZIP bytes stored under a PDF revision name. Test a second sync as well as the reader. On compact phones, wait for the rendered page count or immersive reader before tapping controls that change during preparation.

### Cloud catalog names and related rows
Group a notebook under a same-named document only through its cloud ID and an explicit inclusion link. Filter first, preserve independent actions, and keep unrelated editions distinct. Use the same stable display fallback for blank or literal “(null)” notebook names on the shelf and in the catalog. Never persist a generated display label into the synchronized record.

### Inline links in native text editors

- Keep a single focus owner for each editor. In particular, combining SwiftUI FocusState with an independent updateUIView call to resignFirstResponder can discard all but the first character on iOS. Let the focused modifier control the responder and distinguish external binding changes from selection notifications during typing.
- TextKit selection ranges are UTF-16. Check the active trigger and marked text again before replacement, and use native text replacement to preserve undo and styles. Scope keyboard handlers to the active editor and release them on blur or teardown.
- Anchor suggestions to the text view and clamp them inside the keyboard-adjusted editor viewport. A ScrollView or Form cell alone clips the suggestions. Cancel previous snapshot reads when the token changes, and suppress dismissed tokens until the user moves or edits.

For iOS autocomplete tests, exercise the actual priority UIKeyCommand actions in a hosted text view, including normal Return behavior after dismissal. Use simulator UI tests for tapping and layout, and verify that the unfiltered list appears before entering the query. XCTest on iOS 18.1 can drop a synthetic Escape. See [Apple’s key command priority documentation](https://developer.apple.com/documentation/uikit/uikeycommand/wantspriorityoversystembehavior) and the [hardware keyboard session notes](https://github.com/JoshHrach/WWDC-Summaries/blob/main/WWDC2020/02-swiftui-and-ui-frameworks/10109-support-hardware-keyboards-in-your-app.md).

### Keep unlinked mentions separate from graph edges

Use distinct SwiftUI identities for a suggested mention and a backlink in one LazyVStack. Linking moves the same source UUID between those sections. Reusing the ID can leave a stale Link button where a backlink should be, including after Undo. Exercise this transition while Backlinks is selected. Recheck source and target revisions inside the write transaction and keep quotation text and rich comment runs intact.

Compute the local graph from an immutable snapshot. Walk edges in both directions for distance, retain original directed edges between visible nodes, and send only the resulting subgraph to WebKit. Keep the full index for changing depth or choosing another center without reopening SQLite.

### Reading beside a Notes draft

- Read Option from the current AppKit mouse event when invoking a row or link.
  Global modifier state can already differ when SwiftUI calls the action.
  Verify both paths with an unsaved draft. Ordinary navigation can trigger a
  discard prompt, while pinning must leave the same draft in place.
- Own the pinned snapshot and split fraction in the library workspace, outside
  the compact and wide view branches. Refresh a saved reference independently
  of the editor. Keep drag feedback local to the divider until release and
  restrict its expanded hit area to the center handle.

### Multi-selection history in Notes

- Validate every selected record under one immediate transaction before the
  first mutation. Deleting a parent can detach its selected child, so capture
  each card and its links at the step that removes it. Replay those steps in
  reverse for Undo. Publish one history item after commit and retain the
  original stack on conflict or mid-batch SQLite failure.
- Deleting a Zettel cascades to its review row. Include the precise schedule
  in deletion history and check for later grading before undoing enrollment.
  Append project members through the outline without changing their kind.

### Full-screen graph controls on iPad
Hiding the status bar leaves the multitasking control at top center. In portrait it can intercept Clear Graph Search even when XCTest reports a hittable button. Keep the graph toolbar below that system control on iPad. Check the button frame and verify that tapping it actually removes the query before typing again.

### Vault Health and repair
Resolve references against both Study and vault identifiers on one read snapshot. Count distinct inbound sources, and prefilter candidate Study text with the trigram index before parsing references. A displayed broken link can be stale after sync. Inside the undoable write transaction, check the source revision, the absence of the old target and the existence of any replacement before changing the text. Preserve labels and unrelated rich comments.

### Background OCR and image cards
Keep Vision requests and bounded ImageIO decoding on a shared actor. Propagate cancellation to the specific VNRequest and check for cancellation before applying results. Keep the original image hash and source anchor. Read back the saved card after insertion so the comparison uses SQLite timestamp precision. A late result must skip a switched library, deletion, revised card or open editor. Apply through the normal card history and FTS write path. Generated image captions such as “Image · Page 1” can be shorter than the title rule. Allow an unchanged caption through the editor and persistence validation when correcting the excerpt. Continue to validate edited titles.

On iPad a single-line correction can report a fractional origin through XCTest. Compare visible height with one frame snapshot and 0.001 point of rounding tolerance, as for toolbar hit areas.

### Focused MindMap projections and batch history

- Scope the branch to the repaired parent graph of its layer. Keep the original viewport separate, including the paper inset on mobile. Never save the focused zoom or temporary fold flags as notebook preferences. Fetch the actual rows before editing because a layer can infer parents and a focus can clear positions.
- A user-created title-only parent covering the notebook needs an explicit map order. Without one, imported document root detection can remove the group on reload. Create the parent before changing the anchor or children and undo in reverse order, checking for new references before deleting the parent.
- Include deck memberships, review schedules and tag side effects in the transaction for multi-card operations. Read snapshots at SQLite precision. Keep stroke optional to decode older cloud data and upgrade the link table before a deferred catalog index build returns.

- A single tap competing with double-click title editing can fire after Command is up. Use the window-scoped mouse-down event for Command-click. On mobile, align the breadcrumb to the top of the whole overlay and extend the connector canvas to include label and curve bounds. Keep the original scroll geometry intact. Check captures for cropped pills in both appearances.

### Notebook reading positions and history

Keep the displayed page and the top-edge page with its unscaled PDF offset together. In continuous mode those pages can differ. Store only value types in a notebook trail, keyed by the book hash. Capture the outgoing position before replacing PDFKit's document. Resolve the destination tab’s provisional resume point with the linked excerpt once it opens, so another jump cannot leave an extra Back stop on that tab's previous page. A replay must leave the forward path intact. Drop visits for detached books and reset on notebook changes.

Use the already loaded page count or media duration to refresh catalog metadata on open. Shelf labels must work with unavailable sources. For media, total pages and last page index are whole seconds. Keep clock updates local to the active tab and coalesce persistence. On iPhone the map may open alone, so expose the document pane before testing tab labels and history.

### Reference lookup and PDF suggestions

Normalize and validate identifiers before looking up local entries. Only send a missing identifier to its catalog, validate the returned identifier and pass the record through the BibTeX draft parser before offering a save. Exercise all three transports with offline data. Never rewrite the source just to format a citation.

Rank PDF suggestions on the catalog snapshot without opening files. A suggestion is distinct from a saved link or exact attachment. Recheck both ends inside a transaction at click time to avoid replacing a concurrent manual link. Keep iOS security-scoped access in the bibliography loader. The reverse sheet must never authorize a path read based solely on a saved database link.

### Offline math and code previews

Recognize fenced code before Markdown, Org emphasis or links. Keep edit buffers, RTF tables, sync payloads and exports separate from all rendered runs. A price before a code span can otherwise swallow the next dollar delimiter. Rasterize AppKit's lazy MathImage off the main actor and bound the bitmap cache by bytes. Keep map previews inside their original measured frames so background rendering cannot shift a branch.

Native SwiftPM generates a SwiftMath Bundle.module accessor pointing at the package root and an absolute build directory. A signed .app uses Contents/Resources. Use `bash scripts/build-mac-bundle.sh release` for packaging both products, then copy SwiftMath_SwiftMath.bundle beside MarginGraph_MarginGraphCore.bundle under Contents/Resources. The script uses a compiler file overlay only for the generated SwiftMath accessor. The wrapper follows the same path for debug. Check that a rendered formula survives moving the build-tree font bundle aside. Xcode embeds the package resources automatically on mobile.

### Review schedules and library snapshots

- A card enrolled in a custom deck may already have a schedule before its first grade. Undo must restore the SQLite round-trip value and the previous visit, or remove the new row when there was none. Bury until local midnight without shortening an existing interval. Exclude held cards from both the due queue and early practice.
- Store memory and attempts alongside the schedule, including Zettel JSON. Resolve concurrent schedules as a unit, retaining distinct grades from both devices. Keep deck and notebook preference keys separate even for identical UUIDs. Fetch both preference levels together to keep notebook capture under the existing eight-statement limit. Immutable pre-v30 snapshots can lack both the settings table and the memory column.
- Score only recorded attempts. Older schedules provide a last visit but do not establish which grades were earned. Read the heatmap, forecast and retention from one cancellable snapshot.

### Sync activity and competing text

Observe committed outer SQLite writes and exclude imports with task-local
scope. A hook on every SQL statement schedules sync for rolled-back edits
and echoes remote downloads back into the queue. Cancel queued and active
work on library changes and recheck cancellation at publish and install.
Keep automatic work gated by editing, power and network state.

Persist each competing version before publishing the merged header. Show
a fixed comparison while someone is editing it and recheck the affected
field or exact Org bytes before saving. Reassign an Automerge register
even when the chosen title equals its visible winner, or the next merge
can surface the same alternatives again. Verify local assets from fresh
reads without changing merge bases or contacting the server.

### Org mirror watcher and Emacs capture

Install the FSEvents stream before the first inventory. An atomic save
can set both rename and removal flags on a file that still exists. Let
the mirror recheck the path, match UUIDs and inventory missing paths.
A directory event must take priority over file events in the same batch.
Drain batches serially and flush each CLI report so launch agents and
pipe readers see it while the watcher is running. Publish new captures
by renaming a closed hidden file inside the destination directory.

### Portable exports and coordinate systems

Render saved PDF annotations from a private PDFDocument. The page draw already applies crop and rotation. Apply the CGPDFPage drawing transform separately to page-space card geometry and restore the graphics state before laying out comments. Check a nonzero crop origin at both 0° and 90° by rasterizing the copy, and compare the original bytes after export.

Resolve note filenames and link targets within one read snapshot. Build backlinks from the rendered links, excluding fenced code and omitted outline members. Treat imported filenames as untrusted even after percent decoding. Stage a new directory and finish all attachments before publishing it so an interrupted export cannot replace an earlier copy.

### Lecture transport, transcript cues and posters

- Read the playhead from the current player at key-down. SwiftUI shortcut closures can retain an earlier tick, especially on repeated seeks. Scope native key handling to the active reader window and yield to text entry, sheets and focused map navigation. On iOS 18.1 XCTest can drop shifted arrow events. Exercise UIKit commands through the responder chain in hosted tests as well as testing repeated J/L in the UI.
- Observe loop boundaries independently from progress publishing. Remove observers when switching players and cancel loops when jumping to another excerpt. Preserve matched sidecars when copying media into managed storage and parse them off the main actor.
- Image-only card layout normally hides OCR text. Video excerpts with a poster also carry a deliberate transcript quote. Include that text in both platform renderers and shared height calculations.

### Shortcut delivery, transient controls and Notes swipes

- Keep the app and intents on the same active store. A background capture may arrive before the first scene. Use only an existing, writable startup database in that case and respect data protection. Deliver foreground navigation once to the library scene after sheets and edits finish. Recheck the exact connection and space before and after a shelf sync.
- The iPad multitasking control can overlap a toolbar at the middle divider. Keep toolbar centers clear, let the hidden-toolbar reader fill the display, and dismiss transient anchors on layout breakpoint changes. Preserve preferred pane dimensions and document state. Use the current PDF view for Pencil interactions and ignore gestures during live strokes, text drafts and saves.
- Phone swipes need native List rows, automatic action styles and full swipe disabled for deletion. Use the same transactional history as multi-select. A toast must validate its own history revision before applying Undo. Swipe across the shelf background far enough to trigger refresh, even on a shelf shorter than the viewport.

### Library snapshots and upgrade checks

- A private SQLite connection cannot see another connection’s in-memory database. Hold the existing recursive lock around the entire synchronous read in that case. Locking each SELECT separately lets a committed write split one snapshot across two revisions. Exercise the separate WAL reader on a disposable file too.
- Read-only snapshots of pre-v30 libraries can supply schedules and grades without a review_settings table. Show their history and forecast with default scheduling. Only skip the missing table, so invalid stored preferences still surface.
- Benchmark local catalog metadata on a single offline copy. Never follow book or media paths from a copied database into personal storage. Use generated pixels for comparable OCR timings, and include database lifetime checks after repeated snapshots.

### Release verification and offline equation fonts

Build the two macOS products separately via `bash scripts/build-mac-bundle.sh release`. The generated SwiftPM resource accessor needs the overlay for a relocatable application. Include both MarginGraph_MarginGraphCore.bundle and SwiftMath_SwiftMath.bundle in Contents/Resources before signing. Check the installed math font and helper signature as well as the outer app. Keep the test wrapper and production preference domains separate. Installing a build never requires opening a personal library.

### Imported EPUB chapters and excerpts

- A MarginNote EPUB can contain a batch of unused table-of-contents entries and store a one-based chapter index on the excerpts. Compare chapter labels with the open edition and keep attached, edited and referenced headings. Shelf counts can recognize complete imported batches from metadata without reading any book files. Keep raw database and sync counts intact.
- Resolve excerpt text in the rendered edition on a separate PDFKit document. A sentence can occur in two different chapters. Use a verified parent heading to scope the match and reject ambiguity. Check line wrapping at CJK punctuation, repeated text, a click before resolution and a change of edition. Never write projected page numbers or rectangles into the imported cards.

### Interface appearance

- Store the interface theme per device and apply it at the scene content root. System should remove the appearance override. Keep the isolated test appearance override separate, and leave the ebook’s typography settings alone. Verify a change survives relaunch and that rotation keeps the Settings controls inside the window.

### Book links and imported notebooks

- Compare source topic, book and note IDs before treating a larger count as duplication. MarginNote backup topics may share creation dates, while an active notebook can acquire another book. A synthetic document root can own raw mind links before the first open and parent-linked children afterward. Check both opens and account for merged fragment aliases and hidden roots. A book view must preserve group membership, saved manual choices and the underlying note identities.
- Opening the requested tab should load one graph and one edition. Prepare them off the UI thread, reject stale results after navigation and avoid a full shelf refresh. When hierarchy repair may write, reserve the transaction before reading. Exercise a private reader during an exclusive rollback-journal commit and propagate SQLite errors instead of returning a partial list.

### Keeping navigation and reading responsive

- Refresh review counts on a cancellable snapshot without opening a PDF, and retain existing shelf rows until the new counts arrive. Combine quick captures and the first excerpt page in one snapshot, keeping the excerpt cursor independent of capture count. Release a bibliography reader before ranking suggested matches. Serialize debounced position writes against their originating database and drain them at termination.
- Track temporary PDFKit overlays by document and lifetime, keeping weak references so that clearing a selection touches only reader-owned annotations. Prioritize visible pages and cancel pending work on document changes. A missing source can still have synced cards, so use book identity to scope the map even when only one file is available.

### Reader access during sync

- Coordinate network library snapshots with writes. On rollback journals a reserved writer can block BEGIN IMMEDIATE, and a reader can delay COMMIT. Roll back an optional visit on SQLite busy and read a consistent snapshot. Required changes such as attaching a document, creating a notebook or saving a manual link must still succeed before navigation.

### MarginNote snapshot identity

- A MarginNote BACKUP$ key includes the original notebook UUID and the snapshot time. Older imports retained only the deterministic UUID of the full key. Recover identity by deriving that UUID from an original source index. Equal titles, timestamps, PDF hashes and card counts do not prove that a notebook is historical.
- Keep historical notebooks available through the Study filter. Preserve the original rows, reviews, links and cloud identities. Exclude history from normal document counts and automatic matching, including EPUB heading deductions. Test repeated imports against edited history and compare the original data on a disposable copy.
- After rotating the iPad to portrait, check that the notebook filter still opens after leaving selection mode. The system multitasking control intercepts top-center touches even with the status bar hidden. Keep the entire filter target below it in both orientations.

### OpenCloud notebook backup designations

- A catalog can gain a validated MarginNote backup key while the content digest stays unchanged. Check the designation before skipping a verified subscription or reusing a read-only upload revision. Preserve it across writer generations and repair a missing Automerge field without replacing the cards. Never infer history from a display title or publish a device-wide index.
- Exercise a source-only recovery, an already subscribed peer editing offline, a fresh download and a stopped subscription. Verify the next unchanged sync performs no writes and the Cloud Only row has exactly one date prefix.

### Reference literature and document counts

- A citation-key query only returns independent vault records. Org imports can include empty “Untitled” link stubs, and matching Study cards may have no vault record at all. For linked books, project the current document cards in page order using the shelf’s exact-first book identity, backup exclusions and EPUB heading rules. Count separate citation notes independently and leave the original data intact.
- Include the document identity in the asynchronous request so relinking the same citation refreshes its rows. Read preview columns in a cancellable snapshot and fetch full card contents by card ID on selection. A vault record can share a historical card ID, so preserve the destination kind when navigating.
- MarginNote fragment merges replace standalone fragment rows in `cards` and record `(fragment_id -> owner_id)` in `imported_note_aliases`. Deduplicate unreferenced, unedited, unlinked literature fragments against active `imported_note_aliases` during Org-roam vault import, and suppress matching unedited, unlinked fragments from Reference Citation Notes when their owner Study card is already displayed—keeping any fragment with user body prose, edited excerpt text, or links intact.

### Document reader chrome, selection clearing and live page tracking

- On iOS, tapping blank paper must clear active PDF text selections (`currentSelection` and programmatic `draggedLines` from Text Excerpt / Select Area) without toggling document chrome on the same tap. Record whether a selection was active at touch-down so native PDFKit clears that arrive before double-tap failure disambiguation do not toggle `readerControlsRevealed`.
- Combine's `.throttle(..., scheduler: RunLoop.main, ...)` schedules on `.default` mode and pauses during `UIScrollView` touch tracking (`UITrackingRunLoopMode`), causing severe page-badge lag on iOS. Observe `UIScrollView.contentOffset` directly from `NotebookPDFView.configureScrollView()` (hooked from `layoutSubviews`, `didMoveToWindow`, `Pages.show`, and `Pages.setDisplayMode`) and resolve `liveReadingPage` at viewport center for zero-lag page updates while scrolling.
- Force `NSScrollView.scrollerStyle = .overlay` with zero content/scroller insets on macOS `InteractivePDFView` (and re-apply on `NSScroller.preferredScrollerStyleDidChangeNotification`) so external mice do not reserve an opaque scrollbar track. On iOS, let Document-only (`Read`) mode ignore horizontal container safe areas (keeping visible toolbars padded inside cutouts) and set `automaticallyAdjustsScrollIndicatorInsets = false`.
- Never tint `PDFView.backgroundColor` gray solely to make the `0.5pt` horizontal inter-page gap visible: in any PDF with mixed page widths (e.g. a 441-page scanned book where 2 pages are 7pt wider than the other 439 pages), `PDFView.autoScales` fits the widest page and leaves `PDFView.backgroundColor` visible as gray vertical bars along the left and right edges of every normal page. Keep `PDFView.backgroundColor = .init(white: 1, alpha: 1)` on both macOS and iOS and render full-width `0.5pt` light-gray horizontal page dividers via `CAShapeLayer` (`PDFView.horizontalPageDividerRects()`).
- In Document-only mode on both macOS and iOS, hide the edge restore pill and only show the floating `PDFPageBadge` while the top toolbar is visible; omit the floating page-history pill on iOS while keeping `⌘[` / `⌘]` keyboard shortcuts. On iOS, keep `ignoredEdges = .all` unconditionally in Document-only mode and render the top toolbar/find/tab chrome as a `.overlay(alignment: .top)` (padded by `safeArea.top` on iPhone) rather than toggling rows in a `VStack`, so tapping to show/hide controls never shifts or resizes the PDF scroll surface.
- Never apply `.tint(MarginNoteTheme.Notes.teal)` at the iOS app root (`iOS/App/Library.swift`): doing so turns all `Color.accentColor` controls (cloud synced icons, `New Notebook`, `Import`, selection toolbar, Cloud panel) teal/green instead of macOS system blue. Keep the root untinted so iOS and macOS share the same blue accent theme, reserving `MarginNoteTheme.Notes.teal` strictly for Zettel/Notes surfaces that explicitly style themselves on both platforms.
- Keep all five top-level tabs (`Document`, `Study`, `Notes`, `Review`, `Reference`) visually unified under one design language: warm paper canvas (`MarginNoteTheme.shelfBackground`), matching `MarginNoteTheme.headerBarBackground` single-row top toolbars of identical height (`ShelfLayout.toolbarHeight`), identical top-left light-blue primary pills (`ShelfToolbarPill(kind: .primary)` for `Import` / `+ New`) and secondary grey pills (`ShelfToolbarPill(kind: .secondary)`), unified MarginGraph Blue accents (`MarginNoteTheme.sidebarActiveIndicator`, `MarginNoteTheme.Notes.teal = adaptive(0x1D63C6, 0x7AB8FF)` maintaining ≥ 4.5:1 WCAG AA contrast), and the shared `ShelfEmptyState` / `ShelfEmptyButton` component so empty states and primary buttons match pixel-for-pixel across every tab. Keep `Help & Feedback` consolidated inside the bottom `•••` sidebar menu on both macOS and iOS rather than duplicating a standalone `?` button on the sidebar rail.
- Use the shared `ShelfSearchBar` across all five main pages (`Document`, `Study`, `Notes`, `Review`, `Reference`) on both macOS and iOS: neutral grey background (`Color.secondary.opacity(0.10)`, never white), subtle accent focus border, clear-text button when non-empty, always-visible `×` (`Close Search`) button (never `"Cancel"` or `"Done"` text buttons or missing close controls), hidden by default, animated inline popup directly beneath the top toolbar on sidebar `🔍` / `⌘F` with auto-focus, and unified clear-and-dismiss on `×`, `Esc`, sidebar `🔍` toggle, or tab switch. Inside `Notes`, scope `ZettelWorkspace` search to the active subpage (`Fleeting`, `Literature`, `Permanent`, `Projects`, `All`) with a 1-tap scope toggle to broaden to `All`.
- Never place `ShelfSearchBar` inside a conditional `GeometryReader` branch whose condition depends on keyboard-reduced height (`proxy.size.height < 320 && typing`): when the iOS keyboard animates in, flipping branches tears down and recreates the `TextField`, causing an infinite keyboard-focus flicker loop. Track width with `.onGeometryChange(for: CGFloat.self)` and keep `ShelfSearchBar` in a single stable `VStack` branch.
- On macOS windows using `.windowStyle(.hiddenTitleBar)`, never wrap a top-level tab (`ZettelPage` / `ZettelWorkspace`) in `.clipped()` before applying the warm header/canvas `.background(...ignoresSafeArea(edges: .top))`, or the clipped area exposes a mismatched grey system titlebar strip above the toolbar.
- Share `ShelfTrailingControls` (with pure-SwiftUI `ShelfSortPicker` + `.fixedSize()`) across `Document`, `Study`, and `Review` (`Recent | Name`, `Select`/`Done`, optional `Select All`, and Grid/List toggle) on both macOS and iOS: never use UIKit-backed `Picker(.segmented).frame(width: 130)` inside `ViewThatFits(in: .horizontal)` (such as `Bookshelf.header` on iPad Mini), because `UISegmentedControl` ignores `.frame(width: 130)` when measured by `ViewThatFits` and overflows onto the adjacent `Select` button. Avoid duplicating sidebar `🔍` or top-left `+ New` actions on the trailing edge of iOS toolbars, and never place card-footer `CloudItemButton` (10pt top-aligned) directly inside a toolbar (`CloudZettelButton` must match `ZettelTool`'s 14pt centered icon frame).
- When a user re-selects a previously locally-deleted or stopped document for cloud sync (`CloudSync.select` / `sync(roots:)`), un-exclude its transitively included notebooks (`CloudOverview.expand(ids, in: graph, skipping: [])`) alongside the document so the existing cloud notebook is always downloaded in the same transaction; and always pass live `try db.allTopics()` (never a potentially stale in-memory SwiftUI `topics` array) into `Database.preferredTopic(for:topics:)` (which must also match `topic.lastDocumentMD5`), preventing duplicate notebook creation when opening/highlighting a synced document.
- In `NotebookBrowser` (`NotebookShelf.swift`, shared by macOS and iOS), check `cloud?.isSynced(CloudID(.notebook, id))` in the delete confirmation alert and present `"Delete Locally Only"` / `"Delete Locally and from Cloud"` calling `cloud?.finishLocalDelete(..., alsoDeleteFromCloud:)`, matching the Document shelf cloud delete flow.
- On iOS `PDFSelectionBar`, attach a passive window-level `SelectionTouchObserver` (overriding `canPrevent(_:) -> false` and `canBePrevented(by:) -> false` so PDFKit/UIKit selection gestures cannot cancel it, and ignoring touches inside `strip`) to `window` in `didMoveToWindow()`, scan all `windowScene.windows` in `hasActiveSelectionGesture()` (skipping `UIPinchGestureRecognizer`, `UIScrollView.panGestureRecognizer`, and `self`/`strip`) so grabs in `UITextEffectsWindow` are also detected, hide `strip` & `pill` before `refreshSelection` whenever a touch or selection gesture is active, and pair with `HighlightHandles.setAdjustingSelection(true/false)` so the floating toolbar always disappears during handle movement and reappears on release. Suppress the overlapping native white iOS edit callout menu (`Copy | Select All | Translate | Share...`) in `NotebookPDFView.buildMenu(with:)` (`builder.system == .context`) and `dismissSystemEditMenu()` while keeping `.main` hardware keyboard commands intact; snap settled multi-word selections to include immediately following same-line terminal punctuation (`PDFHighlightResolver.includingTrailingSentencePunctuation`) and use a `0.5pt` edge inset in `PDFHighlightResolver.clampToLine` so narrow trailing periods at the end of paragraphs are easy to select.
- Normalize card titles automatically via `NoteAbstractValidator.normalizeCardTitle(_:)` (collapsing newline characters into one paragraph and truncating over-limit titles cleanly to `≤140` CJK / `≤250` Latin chars at word boundaries without throwing a char-limit warning, and allowing multi-sentence card titles). Apply `normalizeCardTitle` across `"As title"`, `CardEditorSheet`, iOS `CardEditor`, `InlineTitleEditorView`, `ZettelWorkspaceStore`, and `MarginGraphApp` card title mutations. Measure live `characterCount` and `wordCount` in `validateMindMapCardTitle` from the untruncated single-paragraph text (`singleParagraphTitle`) so counters never freeze at the limit, and render the exceeded character count in red via `ValidationResult.exceedsLimit` in `TitleValidationHint` and `ZettelEditor`.
- On iOS, both `Pages.excerpt(topic:)` and `NotebookPDFView.copy(_:)` (`iOS/App/Reader.swift`) must extract text through `PDFHighlightResolver.normalizeExcerptParagraphs(selection)` (matching macOS) instead of raw `selection.string` or `super.copy`, and `PDFHighlightResolver.buildParagraphs` must strip internal newlines inside each `PhysicalLine` so single-paragraph PDF excerpts and copied text never retain raw line-wrap `\n` characters.
- On macOS `InteractivePDFView.handleToolbarColor`, always pass the exact per-line `pending.rects`, `startPos`, and `endPos` on `PDFExcerpt` (and persist them in `ExcerptCoordinator.createCard`) instead of collapsing a multi-line selection into a single 2D bounding box `selection.bounds(for:)`—otherwise `expandBlockRectsIfNeeded` re-expands the bounding box to the full left-to-right width of the first and last lines. During macOS `mouseDragged` handle drags, throttle updates (~30Hz), use raw `doc.selection(from:to:)` without `normalizeExcerptParagraphs`, and draw the live preview in view-space `SelectionCursorOverlayView` instead of mutating `PDFPage.annotations` at 120Hz (which triggers PDFKit tile re-rasterization and spinning beachballs).
- On macOS `InteractivePDFView`, `PDFView.areaOfInterest(for:)` and `PDFPage.selectionForWord(at:)` use exact zero-tolerance glyph boxes, leaving the cursor as `.arrow` (and blocking drag-start selection) even at `dx = 0` right on the leading edge of a capital letter or trailing edge of a period. Override `areaOfInterest(for:)` to union `.textArea` when `nearbyTextSelection(on:near:)` (using a small view-space margin around `pagePoint` via `page.selection(for:)`) finds non-empty text, and fall back to `selectionForDragStart(on:at:)` in `triggerHoldSelection()` so both the I-beam cursor and drag-selection engage smoothly near line edges without affecting far blank-margin clicks.
- Never call `window?.resetCursorRects()` synchronously inside `InteractivePDFView.showToolbar(...)`, `hideToolbar()`, or `showEmphasisToolbar(...)`: when `PDFReaderView.updateNSView(_:context:)` runs inside SwiftUI's `AG::Graph::UpdateStack::update()`, AppKit's `_NSTrackingAreaAKManager resetCursorRects` calls `NSHostingView.hitTest(_:)` → `responderNode` → `updateViewGraph`, re-entering the active AttributeGraph node and hanging the app indefinitely inside `AG::Graph::print_cycle`. Always coalesce and defer cursor-rect resets with `scheduleCursorRectReset()` (`DispatchQueue.main.async`).
- In `AppModel.createExcerpt(_:colorIndex:)` on macOS, never call `navigateToCard(card)` after creating a highlight directly in the PDF: `navigateToCard` creates a `PDFJumpTarget` that calls `scrollToCenter(target:animated: true)` and jolts the PDF viewport even though the user is already viewing the passage. Match `selectCardFromPDF` by setting `selectedCardID`, `selectedPDFCard`, `activeToolbarOwner = .pdf`, and `jumpTarget = nil`, then calling `reloadStudySet()`.
- Present the Edit Note window as a movable floating window so users can uncover document text behind it: on macOS use `floatingEditorPanel` (`NSPanel` with `isMovableByWindowBackground = true`, `.floating` level, `.resizable`), and on iPad use `DraggableCardEditorOverlay` (`ZStack(alignment: .topLeading)` + `.frame` + `.offset`, never `.position`). Place Edit Note (`"pencil"` icon) as the first button on both the MindMap floating toolbar (`MapCardToolbar`) and the saved-highlight floating toolbar (`PDFSelectionCommands`).
  - **iPad NavigationStack Nesting Trap**: Never mount a `NavigationStack`-bearing editor (`Editor`) directly inside `Reader.overlay { ... }` OR via a custom `UIViewControllerRepresentable` presenting a `.overFullScreen` `UIHostingController` on iPad—on iOS 18, both cause `Library`'s outer `NavigationStack(path:)` to unwind `Reader` back to the main bookshelf. Present `DraggableCardEditorOverlay` using SwiftUI's native `.fullScreenCover(item:)` with `.presentationBackground(.clear)`, which keeps the document/mindmap visible behind the draggable card while isolating `Editor`'s `NavigationStack` and propagating all environment values cleanly.
  - **Draggable Overlay Coordinate-Space Flicker Trap**: Never use default `DragGesture()` (`.local` coordinate space) on a handle inside a view whose `.offset(...)` moves with `value.translation`—each offset shifts the handle's local origin, feeding back into `translation` and causing violent frame-by-frame flickering. Always use `DragGesture(minimumDistance: 0, coordinateSpace: .global)`, clamp `committedOffset` in `onEnded`, disable implicit animations via `.transaction { $0.animation = nil }`, and store `let content: Content` (built once in `init`) so drag frames do not rebuild the inner `Editor`.
  - **iOS `Form` `TextEditor` Auto-Sizing**: Inside a SwiftUI `Form`, `TextEditor` stays pinned to its `minHeight` (~2.5 lines) instead of growing for long titles. Wrap the Title `TextEditor` in a `ZStack(alignment: .topLeading)` alongside a hidden `Text(card.title + " ")` sizer (`.fixedSize(horizontal: false, vertical: true)`) with `.frame(minHeight: 84, maxHeight: 190)` so long titles up to 250 chars display completely without clipping.
  - **macOS `NSPanel` Appearance & Tooltip Propagation**: A standalone `NSPanel` does not inherit SwiftUI `.preferredColorScheme` from `AppSettings` (e.g. Light app theme under macOS Dark Mode), **yet** on macOS 15 a `@ViewBuilder` closure hosted in an `NSHostingController` created from an `NSViewRepresentable` *does* leak `@Environment(\.tooltipContainerWidth)` and `PreferenceKey` (`HoveredTooltip`) across windows back into the main window's `.tooltipContainer()`, rendering `Edit Card` color swatch tooltips (e.g. `"Yellow"`) at the top-left corner of the main window. Always read `@Environment(\.colorScheme)` in `FloatingEditorPanelAnchor`, set `panel.appearance = NSAppearance(named: colorScheme == .dark ? .darkAqua : .aqua)`, apply `.tooltipContainer()` directly inside the `NSPanel`'s root view (so it intercepts `HoveredTooltip` and measures in the panel's coordinate space), and apply `.environment(\.colorScheme, colorScheme)` + `.preferredColorScheme(colorScheme)`.
  - **macOS `TooltipContainerModifier` `.offset` Anchor Trap**: `Anchor<CGRect>` (`.bounds`) does not reflect `.offset(x:y:)` applied to an ancestor view like `MapCardToolbar`, causing tooltips (e.g. `"Yellow"`) to jump to the un-offset `(0, 0)` corner of `MindMapCanvasView`; and `NSApp.keyWindow` resolves to the smaller floating `Edit Card` `NSPanel` instead of `NSApp.mainWindow`. Measure button frames with `.onGeometryChange(for: CGRect.self) { $0.frame(in: .global) }`, convert relative to the container's `.global` origin, prefer `NSApp.mainWindow ?? NSApp.keyWindow`, and clear `isHovered` on `NSWindow.didResignKeyNotification` / `.onDisappear`.
- In `PDFSelectionCommands` (shared across macOS and iOS), when displaying actions for an existing saved highlight (`selectedColor != nil`), place `"Edit Note"` first and `"Split View"` second (`savedLeadActions`) ahead of `copyActions` (removing the duplicate trailing `"Edit Card"` icon), so both actions are immediately reachable without scrolling or opening `•••`. On macOS `InteractivePDFView`, cap `PDFPopoverToolbarView` to `bounds.width - 20` with horizontal scrolling when the PDF pane is narrower than the natural toolbar width so the floating toolbar never bleeds past window or pane edges.
- In `ShelfTabLabel` (`SharedShelf.swift`), never place an unconstrained `Color.frame(width: 3)` active indicator as a sibling inside an `HStack`: `Color` has greedy `maxHeight: .infinity`, which stretches every sidebar tab button (`Document`, `Study`, `Notes`, `Review`, `Reference`) into a ~100pt-tall rectangle filled with empty blank space and crowds the vertical sidebar rail. Render the 3pt leading indicator via `.overlay(alignment: .leading)` on the padded label with `.frame(minHeight: 48)` so tabs hug their icon and caption cleanly on both macOS and iOS.
- Hydrate `CloudController.overview` immediately from `CloudSync.cachedOverview` (built synchronously from persisted `subscriptions.json`) when attaching/installing an engine, and attach synchronously in `CloudHost` via `.onChange(..., initial: true)` before `.task(id:)`, so previously synced folders and documents show their blue synced cloud icon from frame 1 instead of flashing the unsynced `arrow.up.circle` icon until background sync finishes.
- When the user explicitly selects an item to sync (`Action.select(id, file)`), preempt any in-flight automatic background sync and run targeted `CloudSync.sync(roots: [id])` so only the newly selected item and its direct `includes` subgraph sync immediately without re-checking thousands of already-verified items (preserving `state.verified` for untouched items). Clicking the unsynced shelf icon (`CloudItemButton`) when a cloud space is already bound triggers `CloudController.quickSync` directly in the background—immediately switching the icon to the cloud icon without opening the OpenCloud modal (clicking an already-synced cloud icon still opens management). For full sync checks, preload SQLite tables and directory listings once in `CloudLibrary.indexedForCapture()`, cache decoded `MergeBase` objects in `CloudSync.baseCache`, and pre-load missing `.base` files / `CloudFileStamp` stats concurrently across bounded workers.
- Install `NSScrollView.installFloatingOverlayScrollers()` once in `MarginGraphApp.init()` (swizzling `NSScrollView.setScrollerStyle:` and `NSScrollView.tile` safely via `class_addMethod`, never swizzling inherited `NSView` methods directly) so every SwiftUI `ScrollView`, `List`, `TextEditor`, and AppKit scroll view keeps floating `.overlay` scrollbars with zero vertical track reservation even when a mouse is attached or `AppleShowScrollBars` is `Always`.
- Never mix `.navigationDestination(isPresented:)` inside a `NavigationStack(path:)` on iOS (as `Bookshelf` previously did for `opened: UUID?`): when `Reader` dismisses while `Bookshelf.onAppear` refreshes `store.books`, SwiftUI re-evaluates the `isPresented` destination with `opened == nil` (`EmptyView()` without `.toolbar(.hidden, for: .navigationBar)`), flashing a blank screen with `< Bookshelf` and the document title. Route all shelf opens (`Bookshelf`, `NotebookShelf`, `ReviewShelf`, `QuickSwitcher`) through value-based `NavigationStack(path:)` destinations (`OpenedBook`, `ImportedStudy`).
- On iOS document toolbars (`PDFToolLayout` + `NotebookToolbar`), never shrink touch buttons down to 20pt slivers or rely on an invisible horizontal scroll strip. Keep toolbar buttons at comfortable touch targets (`38–44pt × 48pt` with `17pt` icons) and progressively fold related tools into clearly badged grouped in-window popovers (`Excerpt Tools`, `Markup Tools`, `Reading Tools`) via `InWindowPopoverContainer` strictly within window bounds. Place a direct Document Only ↔ Split View toggle button immediately before `...` (`Document Options`) on both macOS and iOS.
- For large OpenCloud libraries (`expanded.count > 8`), run read-only `source.capture` + `MergeBase` loading + dirty checking concurrently in a bounded `TaskGroup` (`CloudSync.precheckItems`) and persist refreshed `CloudFileStamp`s immediately on clean items so SMB/NAS latency overlaps across workers instead of checking 1-by-1.
- When deleting a synced document locally on iOS or macOS, prompt the user to choose between **Delete Locally Only** (removes locally and calls `CloudSync.stopAfterLocalDelete` to unsubscribe & exclude the item and its deleted exclusively linked notebooks so future syncs never re-download it) and **Delete Locally and from Cloud** (publishes a `CloudEntry.deleted = true` tombstone at `maxGen + 1` via `CloudSync.deleteFromCloud` so peer devices respect the cloud deletion and never silently resurrect the item on background sync).
- In OpenCloud catalog rows (`CloudOverview.catalogRows` / `CloudPanel`), nest any notebook linked exclusively to a single visible document under that document regardless of minor punctuation/title differences. When a notebook references multiple documents (for example, extra reference books attached to a book's study notebook in `book_md5_list`), nest it under the unique owner document whose normalized alphanumeric title matches the notebook's `displayTitle` (keeping genuinely shared cross-book notebooks at top level), and display the notebook's real `displayTitle` (only adding a short UUID suffix when sibling nested notebooks collide on the exact same title).
- On macOS with NAS/SMB libraries, never run `PDFOutlineItem.sections(in:)` eagerly during `PDFDocumentManager.init` (make `outline` lazy), never open network PDFs directly via random-access SMB `pread()` when a local SSD read cache (`NetworkPDFCache` keyed by `(md5, size, mtime)`) can serve them, skip redundant `.source_path` sidecar lookups for plain PDFs (`knownPlainPDF`), and in `openReader` run PDF loading concurrently with a read-only `Database.fastRead` snapshot (deferring visit timestamp writes and legacy hierarchy repair to a background task after `presentWorkspace()`).

### Delta Sync with Apache CouchDB 3, Garage S3, and Local `cloud_dirty` Outbox

- **Eliminate O(N) Library Scans via SQLite Triggers**: Install an idempotent `cloud_dirty(seq, kind, entity_key)` outbox table and `AFTER INSERT/UPDATE/DELETE` triggers across all synced SQLite tables (`Database.ensureCloudDirtyTracking()`). Wrap internal maintenance (`ensureCloudDirtyTracking`, `pruneCloudDirty`, `deleteCloudDirty`) in `Database.$applyingCloudChanges.withValue(true)` so pruning `cloud_dirty` never notifies `commitListeners` or triggers redundant sync loops. In `CloudSync.syncDelta`, check `fetchChanges(since:)` and `dirtyCloudIDs(since:)` *before* calling `save()` or `localCatalog(remote:)`, gate bibliography re-checks on a lightweight `FileManager.attributesOfItem` stamp diff (`bibliographyChangedOnDisk()`), and return the cached `latestOverview` immediately with zero SQLite catalog scans or disk writes when steady-state has no remote deltas or local dirty rows (preventing periodic 1–2s SMB/NAS lock stalls on the main thread). In `CloudController.run()`, skip `progress` / `overview` / `automation.record` updates on unchanged automatic background checks so SwiftUI doesn't re-render the entire shelf every 30 seconds.
- **Suppress Self-Triggered Dirty Rows Without Dropping Concurrent User Edits**: Inside `CloudSync.syncDelta`'s `db.transaction(immediate: true)` apply block, capture `preApplySeq` before applying remote records and `postApplySeq` immediately after, then delete only `seq > preApplySeq AND seq <= postApplySeq`. Any concurrent user edit committed while network sync was in flight (`dirty.latestSeq < seq <= preApplySeq`) stays intact for the next sync, while zero self-triggered apply rows leak into the next sync.
- **Prevent `_changes` Echo Loops After Local Writes**: After `putDoc` writes to CouchDB, fetch `/_changes?since=delta.lastSeq`; only advance `state.lastSeq` to `tail.lastSeq` when every doc returned in `tail` matches a digest we just wrote (`writtenDigests[id] == doc.entry.digest`). If any peer wrote concurrently, keep `delta.lastSeq` so the next cycle immediately pulls it. Always guard the `feed=longpoll` background monitor against tight spin loops when `lastSeq == nil` or a call returns in `< 2s`.
- **Prevent Remote Tombstone Zombie Resurrection Across Delta Syncs**: When a peer device receives a `deleted: true` tombstone in `syncDelta` (or WebDAV `sync`), it MUST add the tombstoned ID to `state.excluded` before advancing `state.lastSeq` past the tombstone—otherwise, if the item is still a child of a synced parent document (e.g. a duplicate notebook under a synced book), the very next delta sync sees an empty `_changes` feed, re-expands `parent -> child`, sees `remote[child] == nil`, and resurrects the deleted notebook back to CouchDB as `generation: 1` (producing a separate unlinked Cloud-only duplicate on other devices). Use `applyRemoteTombstones` to exclude tombstoned items, safely delete clean unmodified synced local copies (preserving any copy with unsynced local edits or Zettel references), strip excluded+non-remote children from `.document`/`.deck`/`.folder` `includes` in `localCatalog(remote:)`, and never overwrite a remote `deleted: true` tombstone during late `getDoc` or `409 Conflict` retries unless the user explicitly passed `roots?.contains(id) == true`.
- **Automerge `409 Conflict` Re-Merge Base**: On CouchDB `409 Conflict`, never pass an already-merged `attemptMerged` as `baseline` to `CloudMerge`. Accumulate peer Automerge bytes (`peerChanges.append(latest.automergeBytes)`) and re-run `CloudMerge(base: base?.bytes, baseline: base?.baseline, local: projection, peers: peerChanges, notebook: latestItem)` from the original pre-sync common ancestor so Automerge merges causally and `SyncConflict` alternatives compare cleanly against the true common ancestor.
- **Single-Port HTTPS Reverse Proxy & AWS SigV4 Path Preservation**: When proxying both CouchDB (`/db/`) and Garage S3 (`/<bucket>`) behind Nginx on one HTTPS port, proxy `/<bucket>` **without** stripping the bucket prefix and preserve `Host: $http_host` so the client's AWS SigV4 canonical URI (`/<bucket>/mg1-<digest>`) and `Host` (`daily.local:9443`) match byte-for-byte on Garage S3. Validate S3 credentials + bucket access during `listSpaces()` via signed `GET /<bucket>?list-type=2&max-keys=0` so misconfigured S3 keys fail immediately at Connect time.
- **PID-Scoped Accessibility Verification**: Never drive `.build/UITesting/MarginGraph.app` via AppleScript `System Events` when `/Applications/MarginGraph.app` is also running — both share `CFBundleName = "MarginGraph"`, and `System Events` can resolve `window 1` to the wrong instance. Use `AXUIElementCreateApplication(uiPid)` and verify `CGWindowName == "MarginGraph"` strictly on the UI test bundle's PID.
- **Warm Paper Document Tinting (`#F8F2E2`) Without Tinting Overlays or Breaking PDFView White Tests**: PDF pages paint opaque white inside the page stream, so changing `PDFView.backgroundColor` alone only tints outer margins/gaps. Keep `PDFView.backgroundColor` pure white (preserving existing Light/Dark tests) and overlay a non-hit-testing **multiply-blend `#F8F2E2`** surface (`MarginNoteTheme.documentPaperSurface` / `documentPaperNSColor`): on macOS via `PaperTintView` (`layer?.compositingFilter = "multiplyBlendMode"`, `zPosition = 6`, strictly below `SelectionCursorOverlayView` at `20` and `ToolbarHostingView` at `30`), and on iOS via SwiftUI's public `.blendMode(.multiply)` in `PDFSurface` placed strictly between `ReaderPDFPaperSurface` (`ReaderPDFHost` with `externalOverlays`) and `ReaderPDFOverlaySurface` (`ReaderPDFOverlayHost` carrying untinted `handles`, `captureOverlay`, and `selectionBar`). Always keep `ReaderPDFHost(view)` defaulting `externalOverlays: nil` for unit test compatibility, match `hidesPageNumbers` footer mask fills (`SelectionCursorOverlayView` on macOS, `HighlightHandles.footerMasks` on iOS) to `documentPaperNSColor` / `documentPaperUIColor` so masked footers blend invisibly into `#F8F2E2`, and use adaptive `MarginNoteTheme.documentPaper` (`#F8F2E2` light / `#2E2C29` dark) for the `"Main MindMap"` pill, layer dropdown, and active document tabs.
- **Document Tabs Visibility Toggle & Warm Tab Bar**: Expose `"Hide Document Tabs"` / `"Show Document Tabs"` in the shared `DocumentOptionsMenuView` whenever `!studyDocuments.isEmpty` / `!books.isEmpty` (both Split View and Document Only view), backed by `@AppStorage("MarginGraph.showsSplitDocumentTabs")` defaulting to `true`. Style the tab bar with `MarginNoteTheme.documentTabBarBackground` (`#EFEAE0` light / `#262421` dark) and `MarginNoteTheme.separatorColor` (`#E0D9C9` / `#504C45`) hairlines so it sits warmly and quietly behind the active `#F8F2E2` tab instead of cold neutral gray.
- **Floating Toolbar Over Split Divider Pill (`< • >`)**: On both macOS (`StudyWorkspaceView.splitDividerPill` at `zIndex(300)`) and iOS (`PaneHandle` inside `Workspace.overlayPreferenceValue`), the split divider pill sits above both panes so it spans the seam without being clipped by either opaque pane. Report the active floating toolbar's exact rounded pill rect in global coordinates via `NotebookDivider.FloatingToolbarOverlay.post(source:frame:cornerRadius:)` (`"pdf"` from `InteractivePDFView` / `PDFSelectionBar`, `"mindMap"` from `MapCardToolbar`), and apply `NotebookDivider.FloatingToolbarCutoutShape` as both `.mask { ... fill(style: FillStyle(eoFill: true)) }` and `.contentShape(..., eoFill: true)` on the divider pill so overlapping floating toolbars render cleanly on top and keep full hit-testing without losing the non-overlapping pill.
- **Shelf Beachball Fix (`DocumentCardView.docType`)**: `BeachballWatchdog` (`~/Library/Logs/MarginGraph/beachball.log`) caught a 670ms main-thread stall in `DocumentCardView.docType` calling `FileManager.default.fileExists(atPath:)` and reading `.format` sidecars synchronously inside SwiftUI `LazyVGrid` `body`. Never perform synchronous filesystem calls inside shelf card `body`; rely on `document.documentType` (already populated from `.format` on load/import) and pure extension fallback `MediaDocumentHelper.documentType(for:)`.
- **Orphaned Tooltips When Hiding `ToolbarHostingView`**: Setting `toolbarHostingView.isHidden = true` on macOS does NOT fire SwiftUI `.onDisappear` or `onHover(false)` inside the `NSHostingView`, leaving `HoveredTooltip` stranded over blank PDF space after clicking a swatch/button (e.g. `"Blue highlight"`). In `InteractivePDFView.hideToolbar()`, always reset `toolbar.rootView = AnyView(EmptyView())` and post `.marginGraphClearTooltips` (observed by `MarginNoteTooltipModifier` to clear `isHovered`). For the PDF selection bar palette (`PDFSelectionCommands`), use `.accessibilityLabel(names[index] + " highlight")` instead of `.appTooltip(...)` so obvious color dots don't spawn floating tooltips.
- **4.3s Recurring Cloud Sync Beachball (`reloadLibraryInBackground`)**: `BeachballWatchdog` caught repeated `4.1–4.3s` main-thread freezes during Split View inside `MarginGraphApp`'s `.cloudLibrary` callback calling synchronous `model.reloadLibrary()` → `LibraryCatalog(database:)` → `Database.cardCountsByDocument()` over SMB/NAS. Always refresh the shelf catalog off-thread via `model.reloadLibraryInBackground()` (`Task.detached`) in `.cloudLibrary`.
- **macOS Floating Toolbar Click Swallow & Drag Flicker**:
  1. Never call `showToolbar(...)` inside `InteractivePDFView.triggerHoldSelection()` — render the live highlight/handles in `selectionCursorOverlay` during drag and defer `showToolbar(...)` until `mouseUp` so the toolbar never flashes on and off.
  2. Keep `updateToolbarPosition()` alive when `pendingSelection != nil` (even if `activeToolbarOwner` is still `.none` before SwiftUI propagates), cache `lastToolbarSignature` so `showToolbar(...)` does not overwrite `toolbarHostingView.rootView` mid-click, and only update `toolbarCutouts` in `StudyWorkspaceView` / `PaneHandle` when the floating toolbar actually overlaps the divider pill.
- **Cross-Platform Offline Dictionary Module (EN ↔ ZH)**:
  - Use system `zlib` (`inflateInit2_` with windowBits `15 + 32`) instead of `Process()` to decompress `.gz` dictionary packs (such as CC-CEDICT) on both macOS and iOS. Link `-lz` in both `Package.swift` (`.linkedLibrary("z")`) and `iOS/MarginGraph.xcodeproj/project.pbxproj` (`OTHER_LDFLAGS`).
  - `skywind3000/ECDICT`'s `ecdict.mini.csv` is only a ~4 KB sample; use `ecdict.csv` (~66 MB) for real downloadable English → Chinese packs.
  - Under Swift 6 concurrency, capturing `[weak self]` inside a nested `@Sendable` progress closure created within `Task { [weak self] in ... }` fails compilation (`reference to captured var 'self' in concurrently-executing code`). Define the `@Sendable` progress closure outside the `Task` on `@MainActor`.
  - When anchoring `InWindowPopoverContainer` from AppKit `InteractivePDFView`, flip `y` (`bounds.height - f.maxY`) and offset by the `PDFReaderView` container's origin measured with `.onGeometryChange(for: CGPoint.self, of: { $0.frame(in: .named(...)).origin })` so the arrow stays aligned regardless of toolbar/tab-bar visibility.
- **MarginGraph Sync Document Thumbnails (`CloudCoverStore`)**:
  - Store an optional SHA-256 `coverDigest` on `CloudEntry` (omitted when `nil`, preserved across `CloudEntry.latest` and `CloudOverview.all`) and publish compact JPEG thumbnails (`maxDimension: 180`, quality `0.72`) as `mg1-<digest>` blobs so cloud-only documents show covers before downloading full PDFs.
  - Guard cover upload errors so optional thumbnail failures never abort document sync, verify `bytes.cloudDigest == digest` when fetching remote covers, reuse macOS `DocumentCoverStore` previews before touching source files, and mark static `NSCache` properties `nonisolated(unsafe)` for Swift 6 concurrency.
  - During `CloudSync.backfillMissingCovers()`, pause automatic background syncs and long-poll echo handling via `isBackfillingCovers()`, process uploads in bounded parallel batches, never mark an item attempted on interruption or transient errors, and include `overview.remote != result.remote` in `CloudController.run()`'s `overviewChanged` check so peers pulling `coverDigest`-only updates refresh `CloudPanel`.
  - In `LazyVGrid` cover thumbnails (`CloudDocumentThumbnail`), never apply `.aspectRatio(3/4, contentMode: .fit)` directly to an `Image.resizable().scaledToFill()`: landscape video frames or tall covers expand the cell's layout width/height and collide with adjacent cards. Anchor layout strictly on `Color.clear.aspectRatio(3/4, contentMode: .fit).overlay { image.resizable().scaledToFill() }.clipShape(...)`.
- **PDFKit Selection Start Boundaries & `extend(atStart:)` Multiline Bug**:
  - **Trap 1**: On a multiline `PDFSelection`, calling `selection.extend(atStart: -k)` to trim leading punctuation/whitespace can silently no-op, leaving `". The longing..."` intact.
  - **Trap 2**: When starting a drag in the gap before a word (e.g. `"world. The"`), `page.selectionForWord(at:)` returns `"."` on the period's right half (locking `canonicalStart` to the period's left edge) or `" "` inside the space (causing `selectionForDragStart` to fall through and select the entire line).
  - **Rule**: Trim leading boundaries via `selection.range(at: 0, on: firstPage)` + `firstPage.selection(for: NSRange(...))` (`PDFHighlightResolver.trimmingLeadingBoundary(_:startPoint:)`), preserving subsequent ranges/pages. Resolve drag starts via `PDFHighlightResolver.wordSelectionForDragStart(on:at:filter:)` using `selectionForWord(at:)` and `range(at: 0, on:)` **exclusively** — NEVER `PDFPage.characterIndex(at:)` or `characterBounds(at:)`, which Apple PDFKit shifts backward by soft line-break counts on wrapped paragraphs (causing line 3+ selections near `. The` to jump back to the preceding word `world`).
- **macOS `/Applications/MarginGraph.app` Install & Local Network Privacy**:
  - **Trap**: Ad-hoc installs that used `codesign --force --deep`, kept `CFBundleVersion` frozen (e.g. `579` across many rebuilds), skipped `lsregister -f`, or alternated between duplicate `Apple Development` certificates gave the nested helper `margingraph-org-sync` the same `com.broliang.MarginGraph` identifier as the app and left LaunchServices / macOS 15 Local Network privacy out of sync with the new executable UUID/CDHash.
  - **Rule**: Always install via `bash scripts/install-mac-app.sh [debug|release]`. It bumps `CFBundleVersion` (`git rev-list --count HEAD`) and `MarginGraphRevision`, signs `margingraph-org-sync` separately with `com.broliang.MarginGraph.org-sync` before signing `MarginGraph.app` without `--deep`, deterministically chooses the newest valid certificate (matching Xcode), and refreshes LaunchServices with `lsregister -f`.
- **iOS `PDFSelectionBar` Responsiveness & Command Row Caching**:
  - **Trap**: (1) In `setDragSelection`, assigning `reader.draggedLines = lines` *after* `setCurrentSelection` caused `.PDFViewSelectionChanged` to clear handles, re-run `refreshSelection`, and fall into the settle poll while `touchObserver.hasActiveTouches` was still true on pan `.ended`. (2) Calling `rows.removeAll()` in `updateButtons` rebuilt `UIHostingConfiguration` synchronously on every selection/highlight/color/target change (up to 4× in narrow panes). (3) `textAnchor` called `selectionForWord(at:)` twice and `trimmingLeadingBoundary` always extracted `firstPage.string` even for clean starts.
  - **Rule**: Set `reader.draggedLines` before `setCurrentSelection` under an `isSettingDragSelection` guard and lay out immediately; cache measured `UIHostingConfiguration` views by `CommandKey` (with closures reading live `self.showingSaved` / `self.saved` / `self.savedAction` / `self.perform` / `self.noteMenu`); skip `firstPage.string` in `trimmingLeadingBoundary` when the selection doesn't start with whitespace/trailing punctuation and `firstLine.minX > startPoint.x + 0.1`; pass `initialWord` into `wordSelectionForDragStart` to avoid redundant `selectionForWord(at:)` calls.
- **iOS Floating Toolbar Dismissal Delay (~300ms Double-Tap Failure Timeout)**:
  - **Trap**: `ReaderPDFHost.Coordinator.tap` required any double-tap recognizer (`numberOfTapsRequired == 2`, including PDFKit's internal word-selection double-tap) to fail whenever `!tappingNote`. Tapping blank PDF space to dismiss an active selection or saved-highlight toolbar waited ~300–350 ms for the double-tap timeout before `tapPDF` even ran, and `pdfToolbarID = nil` waited for a SwiftUI pass before hiding `PDFSelectionBar`.
  - **Rule**: Skip `shouldRequireFailureOf` for double-tap recognizers when a floating toolbar is active (`hasSavedHighlight || hadSelection || selectionBar.isVisible`), and call `selectionBar.dismissImmediately()` synchronously when dismissing via `tapPDF`, `openLookUp`, `dismissLookupAndToolbar`, or `savedAction` transitions that close the bar.
- **Prevent Standalone Book Imports from Auto-Linking to the Last Opened Notebook**:
  - **Trap**: On macOS, `openDocument(url:attachToTopic: false)` imported a new book from the shelf and immediately called `switchToDocument(document)` while `selectedTopicID` still pointed to whichever notebook was last open (e.g. `Screenplay`). `saveDocumentVisit` blindly wrote `topics.last_document_md5 = newBook.md5`, and `Database.preferredTopic` treated `lastDocumentMD5` as equivalent to membership in `bookMD5List` even for populated notebooks—so opening the newly imported book permanently appended it to the unrelated notebook's `book_md5_list`.
  - **Rule**: (1) In `openDocument`, only call `reloadStudySet()` and `switchToDocument(...)` when `attachToTopic == true`; standalone shelf imports only insert into `documents` and call `reloadLibrary()`. (2) In `saveDocumentVisit` / `recordDocumentVisit`, only update `topic.updatedAt` and `topic.lastDocumentMD5` when `topic.bookMD5List` actually contains `document.md5`. (3) In `Database.preferredTopic`, only fall back to `topic.lastDocumentMD5` when `topic.bookMD5List.isEmpty`.
- **PDF Import Title & Background Import Path on macOS**:
  - **Trap**: (1) `PDFDocumentManager.init` preferred embedded PDF metadata (`PDFDocumentAttribute.titleAttribute`), turning filenames like `"The Art of Character - David Corbett (2013) (alt 1).pdf"` into `"The Art of Character"` (unlike iOS and video/audio imports, which preserve the filename). (2) `openOrImportFile` ran plain PDF imports synchronously on `@MainActor`, blocking on file copy to SMB/NAS, copying back via `NetworkPDFCache`, MD5 hashing, SQLite insert, full `reloadLibrary()`, and `PDFHighlightImporter.hasHighlights(in:)`.
  - **Rule**: Use `(resolvedOriginalURL ?? url).deletingPathExtension().lastPathComponent` for `PDFDocumentManager.title`. Import plain PDFs in `Task.detached` (`importPlainPDFInBackground`): read/hash/scan highlights from the local source file before copying to the managed library, insert in SQLite off `@MainActor`, optimistically insert into `documents`, and refresh via `scheduleLibraryReloadInBackground()`.
- **macOS `detachDocument` / `attachExistingDocument` Optimistic Background Persistence**:
  - **Trap**: `detachDocument` and `attachExistingDocument` synchronously ran SQLite writes, `reloadLibrary()` (full SMB/NAS catalog scan), and `reloadStudySet()` on `@MainActor`, causing multi-second spinning-wheel stalls when clicking Close/Remove in the Manage sheet or document tab bar. Even after moving writes off `@MainActor`, calling `switchToDocument` on every Add inside the Manage sheet, switching PDFs immediately when detaching the active document (often the last remaining one), and running un-debounced `reloadLibraryInBackground()` after every single click caused multi-item batch lag.
  - **Rule**: Update `studyDocuments` / `topics[i]` optimistically on `@MainActor`, persist `db.removeDocument` / `db.addDocument` on `pendingCardWrite` guarded by `pendingDocumentWrites` (rolling back only that item on error), debounce `scheduleLibraryReloadInBackground()` (350ms, awaiting `pendingCardWrite` and skipping while `pendingDocumentWrites > 0`), pass `switchAfterAttach: false` when adding from `StudyDocumentManagementSheet`, defer active-document PDF switching until `finishManagingDocuments()`, and use `LazyVStack` in both sheet lists. On both macOS (`DocumentTabBarView`) and iOS (`Reader.documentTabs`), keep the switcher/overflow and `+` buttons pinned outside the horizontal `ScrollView` and display a trailing warm fade + `ellipsis` (`...`) overflow indicator whenever `tabContentWidth > tabViewportWidth`.
- **iOS 1-Second Long-Press Direct Dictionary Lookup**:
  - **Pattern**: Attach a simultaneous `UILongPressGestureRecognizer` (`minimumPressDuration = 1.0`, `allowableMovement = 10`, `cancelsTouchesInView = false`) on `NotebookPDFView` inside `ReaderPDFHost.Coordinator`. On `.began`, resolve the word under the touch with `page.selectionForWord(at:)` (requiring `word.bounds.insetBy(dx: -4, dy: -4).contains(point)`), call `selectionBar.suppressCurrentTouch()` (cleared on the next `SelectionTouchObserver.touchesBegan`), cancel active selection gestures on `pdf` (`cancelActiveSelectionGestures(except:)`), clear selection without animation (`clearSelectionImmediately()` using `CATransaction.setDisableActions(true)`, `UIView.performWithoutAnimation`, and `setCurrentSelection(nil, animate: false)`), fire light haptic feedback, and open `DictionaryLookupPopoverView` directly without ever showing the floating toolbar. Also clear any trailing selection without animation in `selectionChanged()` while suppressed (guarded against recursion).
- **Offline Pronunciation (`DictionarySpeaker`) & `PDFSelectionCommands` Accessibility Wrapping**:
  - **Pattern**: Use a shared `@MainActor` `DictionarySpeaker` (`AVSpeechSynthesizer` + `AVSpeechSynthesizerDelegate`) holding a strong `activeUtterance: AVSpeechUtterance?` reference so stale `didCancel` callbacks from an interrupted utterance cannot clear `speakingID` for a newer utterance. On iOS, configure `AVAudioSession` with `.playback` / `.spokenAudio` / `.duckOthers` so pronunciation plays even when the silent switch is on, and deactivate with `.notifyOthersOnDeactivation` on completion/stop.
  - **Trap**: Adding icons to `PDFSelectionCommands.annotations` pushes the accessibility (`largeTargets: true`, 44pt targets) row past narrow 320pt panes when `Excerpt` + `Use selection in card` share the same row.
  - **Rule**: In `.paired` and `.stacked` arrangements on iOS, split `annotationIcons` and `excerptActions` onto separate rows when `largeTargets && selectedColor == nil` so all 44pt touch targets fit inside 312pt without shrinking. When running `xcodebuild test` on low-disk machines, pass `-collect-test-diagnostics never` so `log collect` does not exhaust disk space on test failures.
- **iOS PDF Bottom-Margin Selection, Trailing Punctuation, & Stuck `SelectionTouchObserver`**:
  - **Trap 1**: Passing unclamped `endPoint` into `document.selection(from:to:)` (or jumping to the next page across the bottom margin gap) causes PDFKit to return `nil` or drop the selection when the finger enters the blank area below the last line. In addition, clamping `x` to `maxX - 0.5` lands inside narrow trailing punctuation (`.`, `!`, `?`, `)`, quotes), causing PDFKit to stop short and omit the final punctuation mark.
  - **Trap 2**: `SelectionTouchObserver` attached to `UIWindow` gated `suppressToolbarForCurrentTouch = false` behind `wasEmpty` without pruning `.ended`/`.cancelled` touches, and `scheduleSelectionSettle()` spun at 50 Hz checking `hasActiveSelectionGesture()` forever if a recognizer stayed in `.began`/`.changed`. Meanwhile, running `dismissSystemEditMenu()` (full subview walk) and `lineRects(from:)` on every `selectionChanged()` drag frame lagged the main thread.
  - **Rule**: Resolve drag target pages via `selectionTargetPage(for:startingOn:)` (staying on the anchor page in its blank bottom/top margin before the next page's first readable line), clamp drag endpoints via cached `readableLineBounds(on:)` + `PDFHighlightResolver.clampPoint(_:toLineBounds:)` (placing `x` at `maxX + 1.0` when past `maxX` or deep below the last line so narrow trailing punctuation is always included), apply `includingTrailingSentencePunctuation` on drag/handle lift-off, and keep `lastDragSelection` as a fallback so selections never vanish on lift-off. Prune stale touches by `.phase`, ignore touches outside `pdf`, always reset `suppressToolbarForCurrentTouch` on fresh `.began` touches, ignore phantom pan/long-press recognizers when no touches are active, add a 0.25s touchless settle timeout, and defer `lineRects` / throttle `dismissSystemEditMenu()` during active drags.
  - **Trap 3**: Inflating vertical line bands by `±4pt` or choosing `dx` before `dy` on stacked lines causes a wide full-width line above to steal drag points inside a short final line below (e.g. `"studies."` right under `"...case"`). Likewise, keeping `lookupLongPress` enabled when `textTool != nil` or on multi-word/draft selections lets a 1s hold abort selection and clear the highlight.
  - **Rule**: Match exact `[minY, maxY]` bands first, distinguish side-by-side columns (`horizontallyDisjoint && sameRow`) from stacked lines with overlapping font bounding boxes (preferring `midY` vertically on stacked lines), delegate `clampToLine` directly to `clampPoint`, disable `lookupLongPress` when `textTool != nil`, and guard `lookupWord` against aborting active multi-word or draft selections. Call `updatePreview()` directly in `HighlightHandles.pan(.changed)` instead of waiting for the 30fps `CADisplayLink`.
- **iOS Document-Only Blank Tap Deselection After `"As title"` / `"Add note"` / `"Merge"`**:
  - **Trap**: After running `selectionAction` (`.asTitle`, `.addNote`, `.merge`), `selected` stays pointed at `target.id` while `pdfToolbarID` is `nil`, so `activeHighlight` continues showing the highlight handles. In Document Only mode (`documentOnly == true`), `tapPDF` guarded deselection behind `pdfToolbarID != nil || (!documentOnly && ...)`, so tapping blank paper toggled `readerControlsRevealed` instead of deselecting the highlight.
  - **Rule**: Include `activeHighlight != nil` in the blank-paper deselection condition in `tapPDF` so visible selected highlights always deselect on blank tap even in Document Only mode.
- **iOS `UIPanGestureRecognizer` Hysteresis Penalty on `HighlightHandles`**:
  - **Trap**: In `HighlightHandles.pan(.began)`, computing `initialFinger = finger - recognizer.translation(in: self)` fails on iOS because `UIPanGestureRecognizer` swallows the first ~10 pt of movement before transitioning to `.began` and reports `translation == .zero`. Meanwhile, `offset.y` included the handle's `stemHeight / 2` (~7 pt), so dragging the visual blue dot straight down onto the next line (especially a short final line like `"studies."` right under `"...case"`) left `engagedVertical == false` or fell short by ~7 pt.
  - **Rule**: Subclass `UIPanGestureRecognizer` (`KnobPanGestureRecognizer`) to record `initialLocation` in `touchesBegan(_:with:)` before hysteresis. Track `verticalDotGrabOffset = initialLocation.y - dotCenter.y` once the drag moves `>= 4 pt` vertically (keeping pure horizontal drags locked to `startBase.y`, and not adding `height / 2` a second time in `knobGeometry` while `moving === knob`), and verify real touch drags end-to-end in `MobileTests` on the iOS simulator.
- **iOS `Hand / Drag` Native `PDFView` Selection Promotion, Blank-Margin Rescue & `UITextSelectionDisplayInteraction`**:
  - **Trap 1**: In default `Hand / Drag` reading mode (`textTool == nil`), initial word selection uses Apple's built-in `PDFView` (`UITextInteraction`). Leaving `draggedLines` empty kept Apple's native lollipop handles active instead of MarginGraph's `HighlightHandles`, so dragging Apple's native right handle stalled above short final lines (e.g. `"buddy-bonding."`), omitted trailing punctuation, and cleared `pdf.currentSelection` to `nil` mid-drag whenever the finger entered the white bottom/trailing blank area.
  - **Trap 2**: Setting `UITextSelectionDisplayInteraction.isActivated = false` hides duplicate native handles/highlights when `HighlightHandles` takes over, **but** leaving `isActivated == false` after deselection disables subsequent `UITextInteraction` word-selection gestures. Furthermore, `SelectionTouchObserver` (on `UIWindow`) receives `touchesEnded` slightly before `PDFDocumentView`'s `UITextInteraction` commits its own touch-end selection, which can overwrite a promoted rescue selection milliseconds after lift-off. Finally, in `selectionTargetPage(for:startingOn:)`, returning `page(for: point, nearest: false)` before checking `point.y < topTextRect.minY` jumps prematurely onto page `N+1` when dragging into page `N+1`'s blank top margin above its first readable line.
  - **Rule**: (1) Promote interactive user-touch native selections (never programmatic `setCurrentSelection` or Find matches) to `setDragSelection` on lift-off, deactivating `UITextSelectionDisplayInteraction` while `draggedLines` owns the draft and re-activating `setNativeSelectionDisplayActive(true)` on `clearSelection()` / `clearSelectionImmediately()` and live native drags. (2) During continuous single-gesture `Hand / Drag` holds, track `NativeSelectionSession` and compute a clamped live rescue preview (`selectionTargetPage` + `clampedTextPoint` + `includingTrailingSentencePunctuation`) whenever `pdf.currentSelection` drops to `nil` or stalls above/short of the clamped line. (3) Defer touch-end settling via `scheduleSelectionSettle()` and guard newly promoted selections (`protectedPromotedSelection`, cleared on `isProgrammaticClearInProgress` or next `onTouchesBegan`) against late native `UITextInteraction` callbacks. (4) Always apply the `topTextRect.minY` / `bottomTextRect.maxY` blank-margin page-anchor check to `page(for: point, nearest: false) ?? page(for: point, nearest: true)`.
- **Shared `@MainActor` Managers Across Swift 6 (macOS SwiftPM) and Swift 5 (iOS Xcode)**:
  - **Trap**: `iOS/MarginGraph.xcodeproj` compiles shared `MarginGraphCore` files with `-swift-version 5` while macOS SwiftPM compiles with Swift 6. A `@MainActor` class whose `init` default parameter references a computed `static var` (e.g. `defaultEnabled: Bool = PomodoroManager.platformDefaultEnabled`) compiles cleanly on SwiftPM macOS yet fails on the iOS Xcode target (`main actor-isolated static property can not be referenced from a nonisolated context`). Similarly, accessing `Timer` or `[NSObjectProtocol]` inside `nonisolated deinit` fails Swift 6 strict concurrency.
  - **Rule**: Use `static let` constants (or `nonisolated static`) for default parameter values referenced by `@MainActor` initializers, and mark `Timer` / `NotificationCenter` observer tokens cleaned up in `deinit` as `nonisolated(unsafe)`.
- **macOS SwiftUI `.alert` Queued Behind Open `.sheet` + Loading Overlay Flicker on Probe Failure**:
  - **Trap**: When a `.sheet` (`LibraryManagementView`) is presented over the main window, a window-level `.alert("Database Error", ...)` cannot appear until the sheet is dismissed (`Done`). Additionally, setting `isOpeningDatabase = true` before `probeBackupLocation` completes flashes the full-window loading scrim behind the sheet when opening a missing library or unmounted volume.
  - **Rule**: Guard re-entry during probing with a non-visual flag (`isProbingDatabase`) and set `isOpeningDatabase = true` only after `probeBackupLocation` finds a database. Attach `.alert("Database Error", ...)` directly inside `LibraryManagementView` while gating the parent window's `.alert` on `!model.isShowingManageLibraries` so errors display immediately over the sheet without flicker or double-presentation. Use `LibraryManager.missingPathMessage(for:)` to call out unmounted `/Volumes/<name>` volumes explicitly.
- **Shared Motion Tokens, Lockstep `Canvas` Frame Animation & Popover Boundary Clamping**:
  - **Trap 1**: Animating SwiftUI card `.offset(...)` positions independently of `MindMapCanvasView`'s `Canvas` connector layer causes cards and branches to tear apart during fold/unfold or drop settle, because `branchGeometry` and `referenceGeometry` read cached resting coordinates unless flagged moving.
  - **Trap 2**: Under Swift 6 strict concurrency, conforming a SwiftUI `View` struct to `Animatable` triggers `main actor-isolated property 'animatableData' cannot be used to satisfy nonisolated protocol requirement`.
  - **Trap 3**: Animating an `InWindowPopoverContainer`'s `offset` or using bouncy springs causes edge-clamped popovers to overshoot outside window bounds or fly in from `(0, 0)`. Delaying `onDismiss()` for exit fades risks closing a newly opened popover on rapid re-clicks.
  - **Rule**: (1) Use `MotionTokens` (`Sources/MarginGraphCore/Views/MotionTokens.swift`) and `.motionAnimation(...)` so macOS and iOS share critically damped, short, Reduce-Motion-aware curves (120–280 ms, no visible bounce). (2) Drive both `Canvas` connectors and card offsets from one `AnimatableMapContent` (`View, @preconcurrency Animatable`) progress scalar via `MindMapFrameInterpolator.interpolate(...)` clamped to `[0, 1]`, passing `animating: true` so `drawConnectors` recomputes moving branch and reference geometries in lockstep. Cap structural relayout animation at `MotionTokens.mindMapStructuralAnimationLimit` (180 visible cards), cancel `layoutAnimationID` in `onDisappear`, and never animate initial topic/document load (`hasInitialFitted == false`). (3) Apply `InWindowPopoverContainer` entrance scale (`0.96 -> 1.0`) + opacity independently of the clamped `.offset(x: left, y: top)` using a clamped arrow-tip `UnitPoint`, and keep `onDismiss()` synchronous so follow-up clicks stay unblocked. (4) Keep mouse-drag pan inertia (`MindMapFrameInterpolator.clampedPanInertia`) strictly off trackpad `onScroll` events to avoid double-momentum, and skip continuous iOS `PDFView` scroll animation for distant jumps (`> 2×` viewport height) or when Reduce Motion is enabled.
- **Interrupted motion in the reader and mind map**
  - Removing a SwiftUI backdrop with a transition can leave it intercepting the next click. Keep the overlay host mounted and disable hit testing and accessibility immediately on dismissal. Wait for the measured bubble height before showing it. A bottom anchor can flip the bubble above the trigger.
  - Folding a tall subtree can move its parent entirely offscreen. Record the displayed fold control and camera before changing the tree. Compensate for the layout delta at the current zoom, using the same progress for the camera, cards, and connectors. Apply the compensation even when Reduce Motion or the node budget skips interpolation. On iOS, check the applied content offset after UIKit adopts the expanded paper size.
  - For nearby PDF jumps, drive the native scroll offset from its current position. Cancel the old display link when input or navigation changes the destination and record only the settled passage in history. Preserve pending first-layout jumps across zero-to-valid and same-size PDF view callbacks. Repeated layout callbacks alone do not indicate user input.
- **Map scrollbar hit testing on a fully visible axis**
  - The thumb size cap applies only when there is content to scroll. When the padded map fits, use the entire track length as the thumb so travel is zero. Drawing, hit testing and accessibility all depend on that value. Test drag offsets using points inside the capped thumb and test track clicks outside it separately.
  - On macOS an adjustable action can still appear in the accessibility tree after `.accessibilityHidden(true)`. Remove the inactive track from the hierarchy and keep a grabbed track alive through the end of its gesture.
- **Child map UI tests**
  - A fitted card can occupy a point that was empty before a layer switch. Double-tapping there can start inline editing of an existing card. Use the New card form for deterministic setup and verify that the active layer is selected.
  - The outline lists cards from the current layer. Keep that layer open and scope queries to the outline or canvas when the same title appears in both panes.
- **Measuring continuous map and PDF scrolling**
  - A fast open or click can hide missed frames during a pan. Profile the map, PDF and both together. Measure actual travel and record main-thread display-link intervals in memory. Export after each phase. Run CPU sampling and UI automation separately because they can introduce stalls of their own. Callback cadence alone cannot verify GPU presentation.
  - A map pan changes the viewport while layer membership and fold visibility stay fixed. Rebuild the layer list and visible cards with the layout, then cull by viewport. Snapshot observed selection and drag state once per pass. On iOS, read the overscan region in the canvas content so buffering more rows does not invalidate the surrounding scroll controls.
  - iOS PDFKit can deliver repeated layout and scroll callbacks with identical divider geometry. Compare the view bounds and actual seam rectangles before replacing the layer path. If duplicate page assignments no longer publish, notify observers explicitly when changing display modes on the same page.
  - Run the isolated simulator workload directly and check its completion line and travel before using the CSVs. Keep latency from the test runner, screenshots and sampling out of the comparison. Report stalls that remain in direct runs even if a later run is smooth.
  - Check callback gaps against page boundaries on hardware. A cheap scroll callback can still trigger a full notebook refresh on the next frame. Keep the live index synchronous and observe it in the tab, page controls and bookmark views. Preserve notifications for explicit navigation, display changes and other consumers that rely on them.
- **Embedded PDF references and page history**
  - Route an internal reference through the same passage history as the contents panel. Capture the source before PDFKit moves. Keep restoration, Back, Forward and external URLs out of new visits.
  - A Mac text-selection click can be consumed before PDFKit performs the action. Check the link under any highlight, then distinguish a click from a drag. PDFKit reports `PDFAnnotation.type` as `"Link"` while `PDFAnnotationSubtype.link.rawValue` is `"/Link"`.
  - Exercise a real click or tap as well as direct actions. Use the visible arrows beside the page number and verify the scroll offset on both legs. The zero-size keyboard shortcut buttons share their accessibility labels.
- **Mobile bookmarks and restoration**
  - A SwiftUI List inside the vertically fixed-size in-window popover can measure zero tall even with saved bookmarks. Supply a row-based height capped by the pane's available list height. Check the first saved row and scrolling to a distant row.
  - A pending PDF restore can emit a temporary first-page notification. Verify the visible text, tab value and nearest bookmark agree after layout. Keep delayed updates tied to the restored anchor so a subsequent jump takes priority.
  - Read the page number from the document tab and check the Go to Page button separately. On compact toolbars open Reading Tools first. A change of split layout dismisses transient menus, so recheck bounds after reopening from the new anchor.
- **iOS Pomodoro screen-lock & background auto-break reset**:
  - **Trap**: Relying only on SwiftUI `scenePhase` inside `Reader` misses app-wide lock/unlock transitions when a modal or shelf is visible, and listening to `UIApplication.protectedDataDidBecomeAvailableNotification` unconditionally can resume the timer while the device is still unlocked on the Home Screen (`.background`).
  - **Rule**: Register `UIApplication` lifecycle observers (`willResignActive`, `didEnterBackground`, `protectedDataWillBecomeUnavailable` -> `setAppActive(false)`; `didBecomeActive` -> `setAppActive(true)`; `protectedDataDidBecomeAvailable` -> `setAppActive(true)` only when `applicationState == .active`) in `PomodoroManager.startObservingSystemLifecycle()`. Record the earliest `inactiveSinceDate`, and on reactivation reset elapsed reading time, snooze, and stale reminders (while keeping explicit `isOnBreak` / `"I'm Back"` intact) when wall-clock time away is `>= 5 minutes`.
- **iOS Double-Tinted Draft Selection During Handle Drags (`HighlightHandles.preview` over `PDFSelectionBar.tint`)**:
  - **Trap**: When dragging a `HighlightHandles` knob on a `.draft` selection, `PDFSelectionBar.setAdjustingSelection(true)` hid `strip` and `pill` but left `tint.path` visible (and `layoutSubviews()` during auto-scroll kept redrawing it via `drawPassage`). Meanwhile, `HighlightHandles.updatePreview()` painted `preview.path` in the same translucent `MarginNoteTheme.pdfDraftColor` on top of `tint.path`, so overlapping lines blended twice (darker blue) while newly added lines painted once and shrunk-away lines lingered until lift-off.
  - **Rule**: For draft handle drags, seed `HighlightHandles.preview` with `target.lines` in `pan(.began)` before calling `selectionBar?.setAdjustingSelection(true)`, clear `PDFSelectionBar.tint` / `endpoints` when `handleAdjusting` is true (both immediately in `setAdjustingSelection(true)` and inside `drawPassage(_:)` so auto-scroll layouts never resurrect it, while leaving saved emphasis marks untouched), set `actions = ["path": NSNull()]` on both layers, and wrap `finish()` + `setDragSelection(result)` in a single `CATransaction` with `setDisableActions(true)` on release so the color stays constant with zero flash.
  - **Saved highlight drags**: Use `MarginNoteTheme.pdfHighlightOverlayUIColor(for: palette(passage.card.colorIndex), alpha: 0.65)` (sharing `pdfMultiplyOverlayColor` with `pdfDraftColor` so source-over previews match multiply-blend PDF annotations over paper without private `compositingFilter` APIs), seed `preview` with `passage.lines`, temporarily remove only the dragged passage's matching `MarginGraph-<cardID>` `PDFAnnotation`s in `pan(.began)` (keeping sibling segments of multi-passage cards intact), and always restore them in `finish()` so cancellation, errors, or window/document changes never lose annotations.
- **macOS Double-Multiplied Highlight During Handle Drags (`SelectionCursorOverlayView.liveHighlightLayer`)**:
  - **Trap**: On macOS, `SelectionCursorOverlayView.liveHighlightLayer` uses `compositingFilter = "multiplyBlendMode"` with the same `accent.withAlphaComponent(0.65)` (saved) or `pdfDraftColor` (draft) as the underlying `PDFPage` highlight annotation. Because grabbing a saved card handle never hid the matching `MarginGraph-card-highlight` `.base` annotations (and grabbing a `pendingSelection` handle waited until the first throttled `mouseDragged` to call `clearPendingSelection()`), both layers multiplied on top of each other and darkened the highlight while changing the selection area.
  - **Rule**: In `InteractivePDFView.tryBeginHandleDrag`, immediately hand the highlight over to `SelectionCursorOverlayView`: for draft (`pendingSelection`) handles, seed `liveHighlightLayer`, save `originalPending`, and call `clearPendingSelection()` + `clearSelection()`; for saved card handles, remove only the dragged passage's matching `MarginGraph-card-highlight` annotations via `hideHighlightAnnotations(matching:in:)`, seed `liveHighlightLayer`, and call `clearSelection()`. Always restore hidden annotations (and `originalPending` when no selection completed) in `mouseUp`'s `defer` and in `dismissSelectionAndToolbar()`.
- **MindMap Floating Card Toolbar Z-Ordering Over HUD Controls (`MindMapCanvasView`)**:
  - **Trap**: On macOS `MindMapCanvasView`, placing `MapCardToolbar` inside the inner `ZStack` with `.zIndex(180)` trapped it below sibling `.overlay(...)` modifiers attached outside the `ZStack` (`bottomLeftControls` Drag/Select/Zoom/Fit and `MapOverview`/`ShowOverviewButton`), so the Fit button and overview card painted over the dark floating toolbar.
  - **Rule**: Keep `MapCardToolbar` in an `.overlay(alignment: .topLeading)` ordered strictly after the scrollbar, header, bottom-left mode/zoom, and bottom-right overview overlays (matching iOS `ZoomCanvas`'s `MapActionOverlay` placement), and strictly before the popover/context-menu overlay so open menus still appear on top.
- **macOS Modal Sheet Loading Overlays & Library Probe Feedback (`LibraryManagementView`)**:
  - **Trap**: On macOS, a SwiftUI `.sheet(...)` renders in its own modal window above the parent window, so a loading spinner overlay attached only to `ContentView` is hidden behind the Manage Libraries sheet when clicking `Open Library` or `Add Library…`. In addition, `openMarginNoteBackup` only set `isOpeningDatabase = true` after `probeBackupLocation` returned, while `isProbingDatabase` was private and unpublished — leaving zero visual feedback while probing slow or network-mounted volumes. In Light Mode, `ProgressView().controlSize(.large)` on a dark translucent card also renders dark gray unless forced dark.
  - **Rule**: Render shared `LibraryLoadingOverlay` (with `.environment(\.colorScheme, .dark)` inside its dark card) inside both the main window and modal library sheets, expose `@Published private(set) var isProbingDatabase` and `openingLibraryPath` via `isLoadingLibrary` right before the first `await` in `openMarginNoteBackup`, show an inline spinner (`Opening…`) on the clicked row's button, and disable sheet controls while loading.
- **Split View PDF Floating Toolbar Hit-Testing (`InteractivePDFView.hitTest`)**:
  - **Trap**: `InteractivePDFView.hitTest(_ point:)` receives `point` in `superview` coordinates, not `self` coordinates, and `toolbar.hitTest(_:)` expects `toolbar.superview` (`self`) coordinates. Using `let p = toolbar.convert(point, from: self)` shifted hits right by `pdfView.frame.minX` (~600–650pt in Split View), so only the leftmost `Edit Note` button satisfied `toolbar.bounds.contains(p)` while every other button fell through to `PDFDocumentView`.
  - **Rule**: Convert incoming points with `let pointInSelf = superview.map { convert(point, from: $0) } ?? point`, check `toolbar.frame.contains(pointInSelf)`, and call `toolbar.hitTest(pointInSelf) ?? toolbar`.
- **Whole-Phrase Emphasis Toggle & Removal (`PDFReaderView`, `MarginGraphApp`, `Models`)**:
  - **Trap**: `emphasisHit` truncated `phraseRects` to `abs(e.y - rect.y) < 60` (removing multi-line emphasis only line by line), `handleToolbarEmphasize` hid the toolbar instead of toggling to `Unemphasize`, and `deleteEmphasisInCard` recomputed remaining phrase rects while `card.emphasisRects` was still populated (triggering `lineRects(forPhrase:)`'s non-empty fallback). Strict token matching also left orphaned entries in `emphasisList`, keeping emphasis visible on MindMap cards.
  - **Rule**: Use shared `ExcerptSegment.emphasisMatches` and `matchingEmphasisPhrase`, return all rects of the matched phrase in `emphasisHit`, toggle `PDFSelectionCommands` between `Emphasize` and `Unemphasize` while keeping the toolbar visible, pass a copy with `emphasisRects = []` when recomputing remaining phrase rects, and wipe `emphasisRects` plus all card-area `DottedLineAnnotation`s whenever `emphasisList` becomes empty.
- **macOS Fixed-Size Sheet Empty States (`DocumentBibliographySheet`)**:
  - **Trap**: On macOS, putting `ContentUnavailableView` directly inside a `VStack` within a fixed-size `.sheet` frame without `.frame(maxWidth: .infinity, maxHeight: .infinity)` lets `VStack` center both the header bar and the empty state vertically, leaving large blank margins above the header and below the message.
  - **Rule**: Apply `.frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)` to the sheet panel and `.frame(maxWidth: .infinity, maxHeight: .infinity)` to `ContentUnavailableView` (both empty and error states) with `.foregroundStyle(.primary)` on the label.
- **Scoped Cloud Sync Panels & Whole-File `.bib` Sync (`CloudPanel`, `CloudSync`, `CloudLibrary`)**:
  - **Trap**: Listing individual citation entries from large `.bib` files (hundreds/thousands of entries) cluttered the Reference Cloud Sync panel and required scanning/parsing every entry before upload. On download, overwriting an existing `.bib` file could also fail if using `install`'s strict digest guard.
  - **Rule**: Sync external `.bib` files as single `CloudID.bibliographyFile(filename)` records (`"mode" = "file"`, `"filename"`, `"asset.bibfile"` via `snapshot.attach`). Read attached scalar assets with `record.read("asset.bibfile")` (not `record.value(...)`, which expects table row prefixes). Sync `reference_study_links` for each `.bib` file as path-independent `refLink.<citationKeyDigest>` records inside that file record (mapping each device to its own local `bibliography_path`), add `mg_dirty_reflink_*` triggers with a one-time backfill on upgrade, preserve deferred links for topics not yet downloaded locally so steady-state syncs never delete them or churn, and call `reconcileDeferredStudyLinks` when notebooks are applied. Show one row per `.bib` file in `.reference` scope, write updates atomically with `BibTeXLibrary.invalidateCache(for:)`, persist `state.references[id]` after `apply`, and report `refreshedBibliographies` on both standard and delta sync paths so all devices edit and reload the same shared `.bib` file. Keep `CloudID.citation(_:)` working for legacy per-entry records/tests.
- **Delta Sync Spin Loop with Synced `.bib` Files (`CloudSync`, `CloudController`)**:
  - **Trap**: `recordReferenceStamps()` was only called inside the `workSet.isEmpty` early-exit branch of `syncDelta()`, so once any `.bib` file was in `state.references`, `bibliographyChangedOnDisk()` stayed `true` forever, forcing full catalog re-scans (plus `allTopicIDs()` inside the loop and two redundant `library.catalog()` calls after sync) on every tick. Meanwhile `CloudController.listener` had no cooldown when `waitForChanges` returned `hasChanges == true`, amplifying repeated retries and `409 Conflict` (`CloudError.changed`) storms on peer devices.
  - **Rule**: Always call `recordReferenceStamps()` at the end of both `sync()` and `syncDelta()`, reuse `local` topic IDs/catalogs when `updates.isEmpty` and in `overview(local:)`, and add a short backoff sleep in `CloudController.listener` when `error != nil` or a change wakeup completed in under 2 seconds.
- **CloudPanel Toolbar Button Flicker During Background Sync**:
  - **Trap**: Using `.disabled(controller.busy || processing)` on the `Account` button dims and re-enables it on every automatic background sync/refresh.
  - **Rule**: Use `controller.userBusy` (`busy && !automaticSyncRunning`) for toolbar controls in `CloudPanel` so background syncs never flicker interactive buttons.
- **Stale iOS `.bib` Paths Across Rebuilds / Expired Sandbox Grants (`CloudLibrary`, `CloudSync`, `CloudImport`)**:
  - **Trap**: Persisting only raw URLs in `state.references[id]` and `reference_study_links.bibliography_path` breaks when an iOS app container UUID shifts or a Files security-scoped grant expires across relaunch (and reloading a synced file in `iOS/App/Bibliographies.swift` could open a duplicate tab).
  - **Rule**: Persist cloud-managed `.bib` files as container-relative filenames in `Subscriptions.managedReferences`, persist external `.bib` files as security-scoped bookmarks in `Subscriptions.referenceBookmarks` (retaining active scopes in `scopedReferenceURLs` with `deinit` cleanup), migrate legacy `saved.references` transparently in `CloudSync.init`, re-key only stale non-existent `reference_study_links` paths via `Database.reconcileReferenceStudyLinkPaths(for:)`, and use `Bibliographies.reloadFromCloud(_:)` on iOS to replace stale same-name tabs instead of duplicating them. Keep `accessibleBibliographyFile(_:url:)` / `resolvedBibliographyTarget(_:filename:)` as a fallback for cloud re-download if a file is removed externally.
- **Fast Linked BibTeX Lookup (`BibTeXLibrary.findEntry`, `DocumentBibliographySheet`)**:
  - **Trap**: Even when `reference_study_links` already pointed to an exact `(bibliography_path, citation_key)`, `DocumentBibliographyEntry.lookup` called `BibTeXLibrary.load(url)` (which reread the whole file from disk, hashed full UTF-8 `Data`, and parsed every entry), and iOS resolved every unrelated bookmark tab beforehand.
  - **Rule**: Maintain a lock-protected `(path, size, mtime)` `fileCache` plus `entriesByKey` dictionary in `BibTeXLibrary` (invalidated on `save`/`delete`), add `BibTeXLibrary.findEntry(key:in:)` for single-entry raw-byte lookup when no `@string` macros exist, and take the `readEntry` fast path in `DocumentBibliographyEntry.lookup` and iOS `Bibliographies.bibliography` whenever saved links are present.

## Retain the exact iOS installation for renewal

- **Trap** Rebuilding MarginGraph can reuse the same marketing version and build number. Removing device DerivedData loses the exact signed app. Another build with the same numbers can contain different code.
- **Rule** Follow the deployment procedure in `AGENTS.md` for each hardware UDID. When WatchBridge is enrolled, its install helper snapshots the signed app before deployment, checks the new container and keeps the matching archive. Do not substitute an unrelated rebuild or automatically retry an unconfirmed transfer.

- **macOS 27.3+ PDFKit Highlight Note Bubble Icon (`contents` vs `/MarginGraphRole`)**:
  - **Trap**: Starting on macOS 27.3, `PDFKit` renders a yellow speech-bubble note icon at the trailing edge of every `.highlight` (and `.underline`) `PDFAnnotation` whose `contents` property is non-nil — even an empty string `""`. MarginGraph's internal tag `"MarginGraph-card-highlight"` caused a note bubble to appear after every single highlighted line (and mid-line between split line rects).
  - **Rule**: Never store internal MarginGraph overlay tags in `PDFAnnotation.contents` on macOS. Use `PDFAnnotation.marginGraphTag` (backed by custom key `/MarginGraphRole`), leave `contents = nil` for internal overlays in `PDFHighlightResolver.createHighlightAnnotation`, and check `annotation.isMarginGraphAnnotation` (which matches both `marginGraphTag` and legacy `contents` prefixes) in `PDFHighlightImporter` and reader cleanup helpers. Verify rendered highlights stay visually identical to annotations with `contents == nil`.
- **Xcode 27.3 SDK Compilation Traps**:
  - **Trap**: Upgrading to Xcode 27.3 introduced three breaking changes: (1) `CGPDFDictionaryRef`, `CGPDFArrayRef`, and `CGPDFStreamRef` became distinct `swift_wrapper(struct)` types instead of aliasing `OpaquePointer`, (2) `SwiftUI.Document` collides with `MarginGraphCore.Document` in consumer targets importing both (`MarginGraphApp`, `MarginGraphCoreTests`), and (3) stricter isolation/type-checking flags `MapSelectionOverlay.copyText`, `MoveDocumentsToLibrarySheet.onMove`, `MindMapCanvasView.attachDebugPanController()` state wrappers, and complex inline string interpolation in `AddToDeckSheet`.
  - **Rule**: Key PDF object graphs by a typed `ObjectKey` enum (`dictionary`/`array`/`stream`) rather than `OpaquePointer`, keep `typealias Document = MarginGraphCore.Document` in consumer targets importing both `SwiftUI` and `MarginGraphCore`, and mark `@MainActor` explicitly on SwiftUI view callback properties that receive main-actor closures or values.
- **iOS Long-Press Dictionary Popup Latency (`Reader.swift`, `DictionarySpeaker`, `InWindowPopoverContainer`)**:
  - **Trap**: Four cumulative delays slowed down holding a word on iOS: `lookupLongPress.minimumPressDuration = 1.0`, eager `AVSpeechSynthesizer()` instantiation inside `DictionarySpeaker.init` (triggered by `DictionaryLookupPopoverView.init`), `ViewThatFits(in: .vertical)` inside `InWindowPopoverContainer` double-evaluating `DictionaryLookupPopoverView`, and running `manager.lookup` asynchronously inside `.task(id: queryText)` (causing a spinner flash and height jump) while `openLookUp` also wrapped `lookupRequest` in a redundant `MotionTokens.popover` animation transaction.
  - **Rule**: Keep `lookupLongPress.minimumPressDuration` at `0.75` (250 ms faster while staying safely above the `0.65s` Hand-mode word-hold selection flow), instantiate `AVSpeechSynthesizer` lazily on first `speak(...)`, precompute `initialResult` once in `openLookUp` after dismissing the selection bar immediately (skipping duplicate work in `.task(id: queryText)`), and pass `fitsVertically: false` to `InWindowPopoverContainer` for self-scrolling popovers like `DictionaryLookupPopoverView`.
- **iOS 26/27 Edit Card Toolbar & macOS Visual Parity (`Study.swift`)**:
  - **Trap**: In iOS 26/27 Liquid Glass navigation bars, `.buttonStyle(.bordered).controlSize(.small)` on `.cancellationAction` shrinks into a circle and truncates `"Cancel"` to `"..."`. Inside inset-grouped `Form` sections, `.listRowInsets(EdgeInsets(top: 4, leading: 0, ...))` places `"Card Color"` inside the section's top-left rounded corner mask, clipping the `"C"`, and diverges visually from macOS `CardEditorSheet`.
  - **Rule**: Omit `.buttonStyle(.bordered)` on `.cancellationAction` toolbar buttons and keep `.fixedSize(horizontal: true, vertical: false)` on `Cancel`/`Save` labels. Keep `Form` (preserving `collectionViews["cardEditor.form"]` for UI tests) with `.listStyle(.plain)`, `leading/trailing: 20` and `top/bottom: 9` row insets (`spacing: 18`), `MarginNoteTheme.shelfBackground`, `MarginNoteTheme.control` nav bar background, and `Title` `minHeight: 64, maxHeight: 130` to match macOS `CardEditorSheet`.
- **Split View Divider Pill vs Floating Toolbar (`Workspace.swift`)**:
  - **Trap**: The split divider grip's `100×44pt` hit area reaches `50pt` into each pane. Applying `.mask` with a padded cutout visually carves a bite out of the `< • >` pill even when the toolbar doesn't overlap it, and putting `.contentShape(gripMask, eoFill: true)` *outside* `grip` does not override `grip`'s inner `.contentShape(Rectangle())` before `.gesture(...)`, so taps aimed at `Edit Note` still hit the divider gesture.
  - **Rule**: Never visually `.mask` the divider pill with floating toolbar cutouts. Pass `hitMask` into `grip(hitMask:)` and apply `.contentShape(hitMask, eoFill: true)` directly before `.gesture(...)` (with no inner `.contentShape(Rectangle())`), padding hit cutouts by `18pt` (`cornerRadius + 14`) and checking overlap within `24pt`.
- **Tall MindMap Card Reveal Anchoring (`TreeLayout.swift`, `Study.swift`)**:
  - **Trap**: Unconditionally centering `frame.midY` when revealing a card whose scaled height exceeds the viewport pushes its title bar off the top of the screen under the `"Main MindMap"` pill. On iOS, tapping a PDF highlight takes the fast-path `MapScrollPosition.jump(to:commit:)`, which sets `centeredCard` and bypasses `Study.center(_:_:_:)`.
  - **Rule**: Align tall cards (`height * scale > viewportHeight - topClearance - bottomMargin`) by their top edge (`frame.minY`) below top chrome in all three paths: macOS `CanvasViewport.center(on:topMargin:bottomMargin:)`, iOS `Study.center(_:_:_:)`, and iOS `MapScrollPosition.jump(to:commit:)` (plus `anticipate`). Keep normal-height cards centered.
- **macOS Split Divider Drag Flicker (`MarginGraphApp.swift`)**:
  - **Trap**: `makeSplitDragGesture` used `DragGesture(minimumDistance: 2)` (default `.local` coordinate space) on the divider line and pill whose `.offset(x: activeDividerX)` shifts during drag, creating a self-feeding translation oscillation every frame. A 100ms debounce task also committed `self.pdfWidth` mid-drag, triggering `PDFView` reflow while moving. Moving the pill under the cursor also repeatedly fired `.onHover` tooltips on its arrow buttons during drag.
  - **Rule**: Always use `DragGesture(minimumDistance: 2, coordinateSpace: .global)` for offset divider controls, commit `pdfWidth` strictly on `onEnded`, avoid visually `.mask`-ing the pill with toolbar cutouts, freeze `pillGlobalFrame` updates while `isDraggingSplitDivider` is true, post `.marginGraphClearTooltips` on drag start, and suppress the pill arrows' hover hints while dragging (keeping stable `.accessibilityLabel`s).
- **iOS MindMap Overview Close Button Hit Target (`MapOverview.swift`)**:
  - **Trap**: A `44×44` rectangular hit box on the close button covered nearly a third of the `150×100` minimap's width and almost half its height, accidentally hiding the overview when tapping nearby areas to pan.
  - **Rule**: Bound the iOS `Hide Overview Window` hit area to `24×24` with `.contentShape(Circle())` matching the visible `16×16` badge plus `4pt` padding.
- **iOS PDF Scale Not Adapting on Split/Document Switch (`Reader.swift`)**:
  - **Trap**: Switching between Split View and Document View moves `topBars` between the `VStack` and `.overlay(alignment: .top)`, changing both pane width and height. At the same time, setting `pdf.scaleFactor = fit` inside `ReaderPDFHost.layoutSubviews()` silently turned `pdf.autoScales` off in PDFKit. That broke the `pdf.autoScales || abs(pdf.bounds.height - bounds.height) < 0.5` resize guard, leaving the PDF stuck at the previous mode's scale.
  - **Rule**: Track `documentOnly` transitions on `ReaderPDFHost` with `pendingModeRefit` so switching between Split View and Document View always refits the PDF, and re-enable `pdf.autoScales = true` after programmatically applying `pdf.scaleFactor = fit` (keeping pinch preservation on same-mode rotations).
- **iOS PDF Rotation Scale Stale After Safe-Area Change or Zoom Round-Trip (`Reader.swift`)**:
  - **Trap**: Two issues caused wrong scale on portrait ↔ landscape rotation: (1) On iPhone, `layoutSubviews()` ran while `safeAreaInsets` still held the previous orientation's horizontal insets (e.g., `62 + 62` landscape insets applied to `402pt` portrait width = `278pt`), shrinking the PDF well below fit width with no follow-up refit when `safeAreaInsets` updated. (2) After zooming in and returning to normal scale (via pinch or double-tap), PDFKit left `autoScales == false` even though `scaleFactor` was back at `scaleFactorForSizeToFit`, so the rotation guard skipped refitting on both iPhone and iPad.
  - **Rule**: Treat the PDF as fitted when `pdf.autoScales`, `scroll.zoomScale <= scroll.minimumZoomScale * 1.05`, or `pdf.scaleFactor <= pdf.scaleFactorForSizeToFit * 1.05`, and override `safeAreaInsetsDidChange()` on `ReaderPDFHost` to refit whenever horizontal safe-area insets change while fitted.
- **Floating PDF Toolbar Comment, Tag, and "Add to comments" Actions (`PDFSelectionCommands.swift`, `CardEditorSheet.swift`)**:
  - **Trap**: `"Add note"` appeared on both saved highlights (`.edit`) and target-selection toolbars (`.create`), and both the comment bubble (`text.bubble`) and tag (`tag`) buttons simply opened the full Edit Card sheet.
  - **Rule**: Label `.addNote` as `"Add to comments"` and render it only when `hasTarget && selectedColor == nil` (selecting new text with an existing note selected). Route `.comment` and `.tag` to shared in-window popovers (`QuickCardCommentPopover` / `QuickCardTagPopover` inside `InWindowPopoverContainer`) on both macOS and iOS, and keep `RecentTagStore` synced between Quick Tag and `CardEditorTags`. On macOS `InteractivePDFView`, resolve `targetCardID ?? selectedCardID` (not only `selectedCardID`) for toolbar actions so target-card selections work reliably.
- **macOS Selection Cursor Handles Bleeding Over Tab Bar (`PDFReaderView.swift`)**:
  - **Trap**: `SelectionCursorOverlayView` set `layer?.masksToBounds = false` with `zPosition = 20`. When selected or highlighted text scrolled near the top edge of the PDF pane, its blue start handle rendered outside the PDF viewport directly on top of the document tab bar.
  - **Rule**: Always set both `clipsToBounds = true` and `layer?.masksToBounds = true` on `SelectionCursorOverlayView` (matching iOS `HighlightHandles`) so selection handles and live highlight previews stay clipped strictly inside the PDF pane.
- **macOS Floating Toolbar Staying Pinned When Selection Scrolls Offscreen (`PDFReaderView.swift`)**:
  - **Trap**: `showToolbar` and `showEmphasisToolbar` unconditionally clamped `y` inside the visible viewport bounds even when no highlight rect intersected `bounds`, pinning the toolbar forever after scrolling away. Meanwhile `scrollObserver` skipped `updateToolbarPosition()` when `toolbarHostingView?.isHidden == true`, which would prevent the toolbar from reappearing upon scrolling back.
  - **Rule**: In `updateToolbarPosition()`, hide the toolbar when none of the selection/highlight/emphasis rects intersect `bounds` (matching iOS `PDFSelectionBar`). In `scrollObserver`, keep calling `updateToolbarPosition()` while `activeToolbarOwner == .pdf || pendingSelection != nil` so the toolbar reappears seamlessly when scrolling back to the selection.
