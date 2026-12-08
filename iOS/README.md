# MarginGraph for iPhone and iPad

Open `iOS/MarginGraph.xcodeproj` in Xcode and choose the MarginGraph scheme.
The app targets iOS and iPadOS 17 or later. Select your development team for
device builds. The Mac app still builds through Swift Package Manager.

## Study on mobile

- Start with **Try a sample PDF**, import an unlocked PDF or playable audio
  or video from Files, or create an empty notebook with **+**.
- Select text in a PDF and tap **Excerpt**. Search results also work as
  selections. Tap the page counter to jump. More offers single-page reading,
  a table of contents when available, and sharing an annotated copy.
  **Import PDF highlights** also turns existing highlights, underlines and
  strikeouts into cards using the text inside each annotation rectangle.
- Add timestamp cards during playback. Open a card to return to its source.
- Use **More → Documents** to switch books or add another source. On wide
  screens the map or outline appears beside the source. Narrow screens
  switch between views. Pinch the map or use its zoom controls.
- Edit titles, excerpts, plain notes, tags, parents and colors. Fold branches,
  add related links, search the outline, and assign cards to decks.
- Review a notebook from More or a deck from the shelf. Grades use the
  desktop scheduler. Brackets and cloze markup can hide answers.
- Share Markdown, OPML or Org from More. Optionally choose a BibTeX entry
  for the current session's Org exports.

## Transfer an existing library

Use a **trusted standalone snapshot**. On the Mac, SQLite's backup command
includes committed changes in the write-ahead log. Pick a fresh output path.

```sh
sqlite3 -readonly "/path/to/MarginGraph.sqlite" ".backup '/path/to/mobile-copy.sqlite'"
```

Make the snapshot available in Files. In the shelf's library menu, choose
**Import SQLite snapshot**. This creates a separate local library. Open a
notebook and use **Locate source** to attach the same edition of the PDF
or the original media. Files are copied into the app sandbox. Allow space
for the database and copies. Switch libraries from the same menu.

Sharing a database exports a new SQLite snapshot. Keep the source files
separately. The database can contain private notes, paths and retained
import archives. Mobile paths may need relinking elsewhere. Never overwrite
a live Mac library with a snapshot. There is no automatic merge or sync.

## Scope

The mobile target compiles shared database, model, layout, review and
export sources directly. Use the Mac for native MarginNote archives and
legacy metadata recovery, ebook conversion, image excerpts, rich comment
editing, freeform map positioning, advanced PDF replacement, Anki export,
and bibliography or Org-roam file updates. Mobile renders an automatic
tree with reference lines. External media assets embedded in desktop
cards are not transferred by copying the database alone.

## Tests

Run the scheme's tests on an iPhone and an iPad simulator before a device.
The debug UI fixture uses an in-memory database and a generated two-page
PDF. Animations are disabled only for that fixture. Hosted tests cover PDF
annotation export, reconnecting sources, review scheduling, text exports
and audio timestamps. Normal launches open the persistent local library.

```sh
xcodebuild -project iOS/MarginGraph.xcodeproj -scheme MarginGraph \
  -destination 'platform=iOS Simulator,name=iPhone 16' -parallel-testing-enabled NO test
xcodebuild -project iOS/MarginGraph.xcodeproj -scheme MarginGraph \
  -destination 'platform=iOS Simulator,name=iPad mini (A17 Pro)' -parallel-testing-enabled NO test
```
