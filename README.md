# MarginGraph

MarginGraph has a native macOS app and an [iPhone and iPad app](iOS/README.md).

The macOS app supports
- Multi-document PDF reading & excerpting
- Infinite 2D MindMap spatial graph
- Synchronized hierarchical outline
- Flashcard review with Spaced Repetition (SRS)
- Native MarginNote 3 database compatibility & import

## Selective sync with OpenCloud

On a connected device, use **Document → cloud → Account → Export Connection…**
to save an encrypted connection file. On a new device, open **Document →
cloud → Import Connection…**, unlock the file, review it and press
**Connect**. Choose **Sync to Cloud** under
a book, folder, notebook or deck. On another device, choose **Cloud Only**
and **Download & Sync**. A filled cloud under a cover indicates a successful
sync. **Stop Syncing** keeps the local copy. **Remove Download…** verifies
the cloud copy before removing a download from this device.

See [OpenCloud setup, conflict handling and recovery](docs/opencloud.md)
for connection profiles, bibliography entries, offline changes and tests.

## Keyboard navigation

On the shelves, use **⌘1** for Document, **⌘2** for Study, **⌘3** for Notes,
**⌘4** for Review and **⌘5** for Reference. On Mac these shortcuts appear
in the **Workspace** menu. Inside a reader, **⌘1** through **⌘4** switch
layouts. PDF zoom uses **⌘+**, **⌘−** and **⌘0** on Mac.

Press **⌘K** to search documents, notebooks, notes, references and actions.
Use **↑** and **↓** to select a result, **Return** to open it or **Esc** to
close the switcher. Open **Help** and search **Shortcuts & Workflows**
for a specific task, such as distilling a highlight or syncing an Org file.

## Working with Notes

- Click a tag to filter the current list. Combine it with search and use
  **Sort Notes** to browse by update time, creation time, title or number
  of links. Clear the active tag with **×** or **Esc**.
- Press **⇧⌘P** to preview a draft with formatted prose, images and links.
  Press the same keys again to continue editing.
- Choose **More Actions → Add to Review** on a saved Permanent or Literature
  note. Open **Review → Zettel Notes**, recall the details from the abstract,
  then choose **Show Answer** and rate your recall.
- Open **Project Outline** beside a project. Link notes with **+** and move
  them with the arrows. **Project Actions** exports the ordered manuscript
  as Markdown or Org. Removing an entry keeps the original note.

### Turn a reading excerpt into a connected note

1. Type `[[` in a note or Study comment. Enter part of a title, use the
   arrow keys, then press Return or Tab. Escape keeps the text you typed.
   Start a tag with `#` to complete an existing tag.
2. Choose **Open in Split View** on a source note. Keep it visible while
   editing your draft and insert a link from the reference pane. On a Mac
   you can also Option-click a row. When the panes no longer fit, return
   to a wider window to restore the split.
3. To combine sources, Command-click individual rows or Shift-click a
   range on Mac. On a touch screen, use **Select**. Synthesize a Permanent
   note with links to the originals, or merge Fleeting notes in time order.
   Batch tags, project moves, review enrollment and deletion support Undo.
4. In the inspector, check **Unlinked Mentions** and choose **Link** beside
   a relevant passage. **Focus in Graph** shows the neighborhood around
   the note. Choose one hop for direct connections, two for neighbors of
   neighbors, or **Full** to return to the whole graph.
5. Open **Vault Health & Inbox Triage** to process Fleeting notes, connect
   orphans and repair broken links. The Pulse view summarizes recent
   writing and the notes with the most incoming links.

Read mode, card comments and flashcards render math and fenced code offline.
Use `$x^2$` for inline math, `$$` on separate lines for display math and a
language name such as `python` on the opening code fence. Unsupported
formulas stay visible as source. Edit mode keeps the original text.

### Save an independent copy

Choose **Export Notes…** for Markdown or Offline HTML. Open a project or
select a tag first to limit the collection. Choose **Prepare Copy** and
**Save to Folder…**. Keep the output folder together so links and local
images work. In the PDF reader, use **More → Export Annotated PDF…** to
flatten ink and highlights into a new file. Enable note callouts to include
comments. The original PDF stays unchanged.

## MarginNote notebook history

Choose **Study → Filter notebooks → Backups** to browse dated snapshots.
Open a snapshot to see its own cards and links. Switch to **All** to return
to current notebooks. Book totals and automatic book and citation matches
exclude snapshots. Explicit links and existing sync subscriptions remain
intact.

OpenCloud carries the backup designation with each synced notebook. Once
the source device syncs, other devices can see the date in Cloud Only
and recognize the backup on download or on their next sync. They need no
index file. Stopped notebooks stay unchanged until you resume syncing them.

New imports retain the original snapshot key. For an older import that
has lost the designation on every device, run
`python3 scripts/index-marginnote-backups.py /path/to/copy/MarginNotes.sqlite MarginNoteBackups.json`
once on the source Mac against a copy of the original MarginNote database.
Place the resulting file
in the app’s `Library/Application Support/MarginGraph/` directory before
opening the library. The index contains only snapshot identifiers. The app
matches the exact imported UUID and leaves unrelated notebooks alone.
Keep this file private along with the original backup.

## Reading in Document Only

In Split View or Three View, open the document’s three-dot menu and
choose **View Mode → Document Only (1-View)**, or press **⌘1**.
The PDF fills the reader. Click or tap unmarked content once to show
the toolbar and document tabs, then again to hide them. Scrolling keeps
the controls as they are. Open the three-dot menu at the upper right and
choose **Split View**, **Three View** or **MindMap Only** under **View Mode**.
On Mac, **Back** and **Restore Split View** sit beside the document tools.

Each device remembers the last view mode you chose. Opening a book from
**Document** or a notebook from **Study** restores that same choice,
even after restarting the app. Opening a notebook without an attachment
keeps its notes accessible and leaves your saved choice intact.

### Navigate, capture and replay

The shelf and document tabs show saved reading progress. Following a
Study excerpt can switch to another book in the notebook. Use **⌘[** and
**⌘]** to move back and forward between passages. For a scanned page,
choose **Capture Image + OCR** and draw a rectangle. Review the text
before sharing. **Recognize Text (OCR)** also works on saved image cards.
Recognition runs on device and supports English and Chinese.

For a lecture, choose a speed from 0.75× to 2×. Press J or L to seek
five seconds and K to toggle playback. Shift plus an arrow seeks 15
seconds. Set A and then B to repeat a passage. Place a UTF-8 `.srt` or
`.vtt` beside the recording with the same base name, or attach it from
the transcript pane. Search for a phrase, select a cue to seek, then
excerpt the cue to keep its words and timestamp on the map.

## Review scheduling

**Review → Review statistics** shows 12 weeks of activity, a 30-day
forecast, a streak and recall by source. The history starts with recorded
grades. SM-2 is the default. Choose FSRS in the library settings on this
screen or override the scheduler for a single deck. A change applies to
future grades. Bury a card until tomorrow or suspend it until you resume
it. Repeated lapses prompt you to simplify the card. During review, press
Space to reveal, 1–4 to grade, E to edit or Z to undo.

## Reviewing cards by tag

Open **Review → Review by Tag** (or **Tags** on a small screen).
Select one or more card tags, or type a new tag such as `#Important`
and choose **Add**. Choose **Save** to create a custom deck for each
selected tag. Each deck collects matching cards from all notebooks in
the current library and automatically adds cards when you give them
that tag. Matching ignores capitalization and the leading `#`. Use the
card’s Tags field. Hashtags in note text alone do not count.

Removing a tracked tag from a card removes it from that tag’s deck only.
Removing the card from that deck also clears the matching tag on the card.
The card keeps its review history and due date, even if it leaves its
last deck. Adding the tag again restores it to the deck with that history.

Uncheck a tag and save to pause automatic changes. The deck keeps its cards
and their review progress. Recheck the tag to catch up on missed cards.
Deleting the deck stops automatic additions for that tag.

## Selecting cards on the map

Choose **Select** beside the zoom controls on Mac, iPhone or iPad.
Click or tap a card to toggle it, or drag a rectangle to add several
cards at once. **Select all cards** includes offscreen cards on the
current map and skips folded descendants. **Copy selected cards**
places the note content on the clipboard with blank lines between cards.
With the map focused, press **⌘A** to select all cards or **⌘C** to
copy the selection and return to panning. Press **Escape** or choose
**Drag** to leave selection without copying.

Use **Focus Branch** or **⌘.** to isolate a subtree. The breadcrumb
moves up a level and Escape restores the notebook. Command-click cards
or use a selection rectangle to recolor, tag, group, add to a deck or
distill a selection. Choose two cards to label a cross-link, change its
direction or switch between solid and dashed lines.

## References and Org-roam

**Lookup…** accepts a DOI, arXiv ID or ISBN. If no local entry matches,
it sends the identifier to Crossref, arXiv or Open Library. Check the
draft before saving. **Copy citation** offers BibTeX, Org-cite, Pandoc,
APA, Chicago and IEEE.
**Suggested PDFs** uses local metadata. Confirm the match before linking.
You can also start with the book and choose its bibliography entry.

See the [Emacs guide](emacs/README.md) for capture, Study card links,
two-way sync and the optional mirror watcher.

1. Open **Reference** and choose **Open Bibliography…**. Select the same UTF-8 `.bib`
   files you open in Ebib. Use **New Bibliography…** if you need an empty database.
   Pick the file that should receive new entries.
2. Choose **Literature Folder…** and select your Org-roam `literature` directory.
3. Use **Add Entry…** or **Edit…** to change individual field names and values.
   **Add Field** lets you search common fields for the entry type or enter a custom
   name. The minus button removes a field.
   You can also enter an ISBN with **From ISBN…** or pick a PDF with **From PDF…**.
   PDF lookup checks the text, uses local OCR for scanned front matter, and queries
   Open Library by ISBN. PDF metadata and front matter
   provide a draft when a lookup returns no result or no ISBN is available.
4. Select an entry and choose **Open PDF & Mind Map** to open its study workspace.
   Automatic matching prefers the book’s own notebook. If its current notes
   belong to a multi-book notebook, the map focuses on that book. Open the
   notebook from **Study** to see all books together. Both views edit the
   same cards. A notebook you choose with **Change Link…** takes precedence.
   Use **Link Notebook…** or **Locate PDF…** when MarginGraph needs help finding it.
   **Open Literature Note…** opens the Org-roam note for a book or video.
5. In a study notebook, **Export to Emacs Org** attaches the source PDF to its
   BibTeX entry, links the entry to the notebook, and exports the literature note.
   Re-export reuses the citation key, keeps previous attachments, and adds missing
   card IDs to the existing Org note while preserving its text and headings.

### Import a vault into Notes

Choose **Notes → Permanent → Import Vault…** and select the directory
containing `roam/` and optionally `ebib/refs.bib`. The same picker accepts
Romantic Note vaults with `notes/`. For a one-way import from Terminal, run

```sh
swift run margingraph-org-sync import-vault --db /path/to/MarginGraph.sqlite --vault /path/to/vault --json
```

The Org-roam importer reads the source without changing it. Top-level and
wiki notes become Permanent, with a wiki tag on the latter. Fleeting notes
and project folders keep their own sections. Literature headings reuse
Study cards by UUID. Linked book roots, books with prose and books without
matching cards keep their own notes. Existing local notes and saved
reference choices are preserved. If a course spans multiple notebooks,
the notebook and document with the most matching cards represent its key.
Ties use the first match in the file.

Review the summary for legacy titles, missing images and bibliography
keys. An unresolved Org ID rolls back the database import. Select the same
bibliography in **Reference** to use the Study links. The separate two-way
Org-roam sync feature needs its own dedicated mirror directory.

MarginGraph writes the selected bibliography directly. Save pending edits in Ebib
before changing an entry in MarginGraph, and reload Ebib after an external edit.
