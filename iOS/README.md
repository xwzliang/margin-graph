# MarginGraph for iPhone and iPad

Open `iOS/MarginGraph.xcodeproj` in Xcode and choose the MarginGraph scheme.
The app targets iOS and iPadOS 17 or later. Select your development team for
device builds. The Mac app still builds through Swift Package Manager.

Both the library and Study windows hide the status bar, including in
full-screen editors. Toolbars still respect the iPhone camera cutout and
landscape insets. The system can temporarily reveal its own controls.

## OpenCloud libraries

To reuse a saved account, choose **Document → OpenCloud → Account →
Export Connection…** on the connected device. Save the encrypted JSON
file and send it privately to your iPhone or iPad. In **OpenCloud**,
choose **Import Connection…** (under **Account** if already connected),
unlock the file with the transfer password, review the settings and
choose **Connect**. This shares the same app token across devices.

Connect once per device to the same WebDAV root as the Mac. The built-in
and default libraries use the existing `main/` folder unless you already
chose a named cloud library. The same applies to a local library named
`main`. A local library named `testing` never defaults to `main/`.

Open **Document → OpenCloud** to check the current folder. Use **Switch…**
to choose another folder. If `main/` is absent or another local library
has no binding, choose a folder or tap **Create & Use**. **Cloud Only**
lets you download individual items.

Keep separate local libraries for separate cloud libraries. Personal
`main` belongs with `main/`. Agent tests use `testing` with `testing/`
or isolated fixtures. Books, notebooks, decks, bibliographies and Zettel
vaults stay isolated by cloud folder. **Switch…** keeps local files and
cloud copies and restores the selected folder’s subscriptions. iPhone and
iPad no longer offer **Root (Legacy)**. When an old root binding switches
to `main/`, its local files stay in place. Select items again in `main/`
if they were only subscribed in the old root.
See [OpenCloud setup and switching](../docs/opencloud.md).

On a connected Document, Study or Review shelf, pull down at the top to
sync the selected items. **Sync complete** confirms a new successful
check. If an error opens the cloud panel, inspect **Sync health**. For a
book that shares its name with several notebooks, expand **Show notebooks**
to see each one. Download the document to read a source-only EPUB. Its
first opening can take longer while the device prepares the reading copy.

## Shortcuts and input

Open the intended library once before setting up Shortcuts. Find MarginGraph
in Shortcuts and choose one of these actions.

- **Capture Fleeting Note** accepts text without opening the shelf. Try
  “Capture a thought in MarginGraph” with Siri, or assign the shortcut to
  a supported Action Button or Lock Screen control. If the database is
  protected, unlock the device and open the library first.
- **Open Due Reviews** opens **Study schedule**. Start a library review
  or choose a deck, notebook or Zettel Notes.
- **Search MarginGraph** opens the switcher with your search text.

In a compact Notes list, swipe right to bookmark a row with `#bookmark`
or enroll an eligible Permanent or Literature note in Review. Swipe left
to tag or delete. Tap **Undo** on the confirmation to reverse the change.
For multiple rows, close the swipe actions and tap **Select**.

On iPad, double-tap or squeeze a compatible Pencil in the reader. The
system preference determines whether to switch to the eraser, restore the
previous tool or show its palette. Disabled actions stay disabled. Haptics
after grading and excerpt capture depend on device support. Changing
between compact and wide layouts closes transient menus. The selected layout returns when
there is enough room, including after a rotation or split-window resize.

## Notes

Tap the bolt on the shelf or **Quick Fleeting Capture** in Notebook
Settings to save a thought without leaving the current screen. On Mac,
press **⇧⌘N** to capture and **⌘Return** to save. In Notes, use **⌘F**
to focus Search All Notes, **⌘N** to create in the current mode and
**↑** or **↓** to browse the list when you are outside a text field.
In Projects, **⌘N** creates a project at the top level or a note inside
the selected project.

Open **More Actions** (•••) for conversions, source navigation, cancellation
and deletion. Edit the location beside a quote to cite a printed page or
a timestamp. Editing a Study card’s citation label leaves its actual
PDF or media position intact. Clear the label to restore the original
location. Tap a tag to filter the list, its **×** to remove it from the
note or **+ tag** to find or create a tag. The **×** above the list clears
the filter. Use **Sort Notes** to order matches by date, title or links.

- Tap **Search library → Quick Switcher** or press **⌘K**. Type a title,
  citation or action and tap the result. **↑**, **↓**, **Return** and
  **Escape** work with a hardware keyboard. Search **Help** for workflows.
- Tap the eye or press **⇧⌘P** to preview formatted text and follow links.
  Tap the pencil to continue editing the same draft.
- Choose **More Actions → Add to Review** on a saved Permanent or
  Literature note. Open **Review → Zettel Notes** to reveal and rate it.
- Open **Project Outline** to link and reorder notes. The arrows support
  Undo and Redo. Use **Project Actions** to save a Markdown or Org draft.

- **Fleeting** holds quick notes and untitled reading excerpts. Quick notes
  autosave after a short pause. Convert one to Permanent or Literature,
  enter a valid abstract and save. Under **Reading Excerpts**, open the
  source in Study, distill a Literature Note or promote a Permanent Note.
- Write a single sentence for a Permanent or Literature abstract or a
  named Study card. Use 6–140 characters for CJK, or at least five words
  and at most 250 characters otherwise. Fleeting notes and unpromoted
  excerpts may stay untitled. Undo can restore an older title.
- **Literature** shows literature notes and titled Study cards together.
  Edit a Study card here or open an untitled Reading Excerpt in Fleeting.
  Saving a valid abstract on an excerpt moves it into Literature. A
  distilled Literature note takes its source card’s place in the list.
- **Search All Notes** finds all four kinds and Study cards. Use spaces
  between search terms or regular expressions. The library magnifier also
  lists Zettel notes. Undo and Redo in Notes keep up to 100 changes for
  the current library. Long-press a row to delete it with confirmation.
- In **Reference**, select an entry and use **New Literature Note** below
  Study. **Literature Notes** lists the linked document’s current cards in
  reading order. Select a card to open its original in Notes. When cards
  are present, separate notes saved under the citation key appear below
  them as **Citation Notes**. Entries without cards show those notes directly.
  Tap the citation in Notes to return to the matching bibliography.
  Choose **More Actions → Edit Citation Key** to change the key.
- Hold a MindMap card or open **Edit Card** to distill or promote it.
  Distillation copies the excerpt, location, tags and comments. Turn off
  **Also set MindMap card title** to leave an untitled excerpt in Fleeting.
  Promotion links to the latest Literature Note distilled from the card,
  or to the card itself. **Linked Zettel Notes** in the editor opens notes
  that use the card as a source or link to it in their text.
  Choose **Link → Link to Zettel Note** on a selected map card to find a
  Permanent or Literature note. Save to keep the link in the comments,
  or tap the link pill to save and open the note. **Links Inspector**
  shows linked passages and the source of Study backlinks.
- **Permanent** includes Literature by default. The eye hides or shows it.
  Search accepts space-separated regular expressions in any order. Use
  **Import Vault…** to choose an Org-roam root containing `roam/` and
  optionally `ebib/refs.bib`, or a Romantic Note vault or its notes folder.
  Org-roam imports preserve existing notes and reuse Study cards by UUID.
  Review the summary for missing attachments and legacy abstracts.
- Open **Graph** in Permanent to explore saved notes and linked Study
  cards offline. Search a title, citation key or source. Return or the
  match count focuses the best result. Its neighbors stay visible.
  Toggle Permanent, Literature or Study to filter the map. **Connected
  only** hides nodes without a visible link. On narrow screens, open
  **Graph Filters** beside the search field. Tap a node to preview it,
  then double-tap the node or choose **Open in Notes**. On Mac, hover
  to preview, click to open and use **⌘F** to search the graph.
  **Fit Graph** recenters the visible nodes in either 2D or 3D.
- With OpenCloud connected, use the cloud button in Notes to sync
  **Zettelkasten Notes** as one vault. This includes Fleeting and Project
  notes, project outlines, review schedules and embedded images. Removing
  a download keeps the cloud copy and images shared with other content.
- **Projects** groups working notes. The title is optional if there is
  content. The link picker offers notes in the current project and
  Permanent and Literature notes.
- The editor appends note links, web links and images to the detail.
  Open a link below the text, tap a thumbnail to preview an image, or
  browse saved links in the inspector.
  A narrow window opens the editor from the list and shows links in a
  sheet. Wider windows show the list beside the editor and dock the
  inspector when it fits. Resizing keeps the current draft.

Type `[[` or `#` in a note or Study comment for link and tag suggestions.
The compact editor keeps the choices above the keyboard. **Open in Split
View** pins a reference alongside your draft when space allows. Use
**Vault Health & Inbox Triage** to review orphans and broken links. See
[working with Notes](../README.md#working-with-notes) for linked drafts,
offline math, exports and the local graph.

## Study on mobile

- **Document**, **Study**, **Notes**, **Review** and **Reference** move from the Mac
  sidebar to the bottom bar when the window is narrow. The labels grow
  together up to the space available. At accessibility text sizes, touch
  and hold a tab to see its larger icon and name.
- Start with **Try a sample PDF**, import a FictionBook, Markdown file, plain-text book, unprotected EPUB, unlocked PDF,
  or playable audio or video from Files, or create an empty notebook with **+**.
- With a hardware keyboard on the shelf or in a notebook, press **⌘O**
  to open one or more documents from Files. Each opens in its own
  notebook or an existing one that uses the book. **⇧⌘O** starts the
  MarginNote database or backup import. On iOS, choose the current
  library or a new library before selecting the file. **⇧⌘L** opens
  Manage Libraries. Finish a card title, drawing or selection first.
- From Files or another app, choose **Share → MarginGraph** (look under
  **More** if needed) to open a book or media file. MarginGraph reads a
  copy into the active library and opens it in the reader. When browsing
  a folder on the Document shelf, new files go there. Opening the same
  content again reuses the existing book and keeps its folder. A marked
  PDF offers to turn its highlights into cards on first import.
  Finish any open editor before the file appears. MarginNote packages
  ask which library to use. Use the import picker for generic ZIP and
  SQLite files, including FictionBook files ending in `.fb2.zip`.
- **Import PDF, ebook or media** accepts FictionBook (`.fb2`, `.zfb2` or `.fb2.zip`), EPUB, HTML, Safari Web Archive, rich text (`.rtf`), Markdown (`.md` or `.markdown`),
  Word documents (`.docx`) and plain text (`.txt` or `.text`) from Files on the shelf or
  inside a notebook. The app keeps the original and prints the chapters
  locally into a searchable PDF in reading order. The contents list jumps
  to the start of each linked chapter. A compressed FictionBook must contain one
  book. Its sections, including nested sections, appear in reading order.
  Embedded PNG, JPEG, GIF and WebP illustrations appear in the PDF.
  Rich text, HTML, HTM, XHTML and Safari Web Archive use a continuous PDF
  page with the same width as the Mac reader. For a web page with separate
  images or stylesheets, save it as a Safari Web Archive before importing.
  A standalone HTML file can use embedded images and styles. The Files picker
  grants access to the selected document. Archived pages render offline from
  their saved main page and resources. Embedded frames stay closed.
  Markdown uses level-one and level-two
  headings. Plain text recognizes chapter headings such as “Chapter I”. Publisher scripts and remote assets
  are disabled. Encrypted chapters are unsupported.
- Word documents open as a continuous searchable PDF. The contents list jumps
  to styled headings. Reading Appearance adjusts the edition, and **Share
  original DOCX** returns the original Word file with its formatting intact.
  The reading edition includes the main document text, inline emphasis,
  numbered lists, tables and embedded pictures. Headers, footers, footnotes,
  charts and other embedded Office objects remain in the original file.
- Import a **CBZ** comic from Files to read its fixed pages. The reader sorts
  image paths in natural order (page 2 before page 10), preserves each
  page’s proportions and uses the title and writer from ComicInfo.xml
  when available. Use **Document Options → More document actions → Share original CBZ** to retrieve the archive.
- Choose **Reading Appearance…** in Document Options, or the type button
  beside bookmarks. The panel stays inside the document pane. Adjust font
  size, spacing or family to preview the newly typeset pages at your reading
  position. **Apply** saves the preview. **Cancel** or tapping outside keeps
  the previous edition. **Reset** previews the Mac defaults.
- Reflow updates unmarked mobile editions across notebooks and estimates
  the new reading position. For books with cards, bookmarks, drawings,
  PDF history or an imported layout, **Save Copy** adds a separate edition
  to the current notebook. Existing notes stay attached to their pages.
  Use **Share original FictionBook**, **Share original EPUB**, **Share original Markdown**, **Share original HTML**, **Share original RTF** or **Share original text**
  in **Document Options → More document actions** to retrieve the source file.
- The library uses the Mac destinations **Document**, **Study**, **Notes**, **Review**
  and **Reference**. Windows with at least 652 points of usable width put
  them on the left, including landscape phones with enough room. The sidebar
  scrolls if the keyboard leaves too little height. Narrower windows keep
  navigation along the bottom. Rotating preserves selected books.
  The magnifying glass searches across sections.
- Open **Manage Libraries…** on the wide Document shelf or choose
  **Libraries → Manage Libraries…** in a narrow window to see the active
  library, set a startup default, or open another library. The ellipsis at
  the bottom of the sidebar opens the same menu beside the sidebar. On
  narrow screens it opens below the Libraries button. The card uses the
  Mac width when space permits, with 44-point touch targets. It scrolls
  in short windows. Tap the back row to return from a submenu or tap
  outside the card or press Escape to close it. **Library Tools…** groups library creation,
  transfers and snapshots. **Rename Library** sets a local alias. The original
  name stays visible in parentheses. Save and Cancel sit beside the field
  when space permits and move below it in narrower windows. You can rotate
  while editing. Clear the alias and save to restore the original name.
  Files keep their names. **Set as Default** takes effect on the next launch.
  Choose **Switch to Default Library** to open it now, or **Use Last Opened**
  to resume opening the most recently used library at startup.
  **Libraries…** in the menu lists the last ten libraries
  you opened, most recent first. Older entries appear under **Other Libraries**.
  Changing an alias updates the list without changing the order.
- **Add Library…** creates a library or imports a copy from Files. In
  **Manage Libraries…**, the trash button removes a library from the list
  and keeps its books, cards and alias on this device. This does not free
  storage. Choose **Add Library… → Restore Library…** to list it again.
  The first local library stays registered. Removing the active library
  opens your default, or the first library if there is no other default.
  Removing an explicit default resets it to the first library. The Mac
  Finder action is unavailable for these app-private files.
- **Study** shares the Mac notebook grid, list, filters and **Recent** or
  **Name** sort order. Tap the magnifying glass to search titles. On a short
  screen, dismiss the keyboard to restore the full header. Tap **New** to
  create a notebook or the ellipsis to open, rename or delete one. Long
  press a notebook to copy its link.
- The small preview on a Study cover uses the last-read book in the
  notebook, or its first tab. When a transferred notebook has incomplete
  links, the shelf and reader can match shortened book IDs, card sources,
  the saved last-read book, and finally a title or filename. Detaching a
  book excludes it from these matches. A preview needs a local source file.
- **Select All** applies to the current results. Filtering keeps earlier
  selections. Check the number hidden and the card count before confirming
  deletion. Deleting a notebook permanently removes its cards and review
  schedules. The source documents, bookmarks and other notebooks remain.
  Close the notebook in other windows first.
- **Reference** opens the Mac bibliography workspace. With no file open,
  choose **Notebook citations** below the prompt to see saved copies and
  notebooks without a citation. With files open, use the **Notebook
  citations** tab. Search by notebook name or BibTeX text, tap a row to
  manage its entry, or tap the book icon to open the notebook.
- In **Reference**, choose **Open Bibliography…** for one or more UTF-8
  `.bib` or `.bibtex` files, or **New Bibliography…** to create one in Files.
  Files open in selection order with the first readable one selected.
  Unreadable files are listed separately. **Close** selects the first
  remaining file. Closing the last file returns to the empty workspace.
  The file tabs come first, followed by **Close** and **Reload**.
  **Notebook citations** stays at the trailing edge and uses a books icon
  in narrow windows. When the tabs fill the row, swipe through them.
  The selected tab scrolls into view after a
  resize or tab change. Long names shorten in the middle to keep the end of
  the filename visible. **Close** removes a tab and leaves the file
  intact. The app remembers tabs and selected keys when the provider grants
  continuing access. Reopen a file in Files if access expires.
- Search by title, author, key, type, year or ISBN. Wide windows show the
  Mac list and detail panes side by side. Filtering the list keeps the selected
  reference and its Study actions open, even with no matches. Clearing the
  search reveals the selected entry again in a long list. In narrow
  windows, tap an entry for details and **References** to return to the
  filtered list. In short windows, **Done** beside search restores the file
  controls. The plus beside search opens entry actions when they cannot fit.
- **Add Entry…**, **From ISBN…** and **From PDF…** prepare entries for review.
  **Look Up** checks ISBN-10 and ISBN-13 across open bibliographies first.
  A unique match opens in its own tab, even offline. Otherwise the app
  sends the valid ISBN to Open Library. Review the draft before choosing
  **Save Entry**. PDF inspection runs locally and omits temporary Files
  paths. Close unavailable tabs before checking for duplicate keys.
- **Add Reference** and **Edit Reference** use the Mac’s 630 × 530 pt panel
  when it fits. The field rows leave room for 44 pt touch targets. With
  less space, the editor scrolls the column headings with the fields and
  moves **Add Field** beside the preview. If the keyboard leaves a short,
  wide window, **Entry type** and **Citation key** sit beside their inputs.
  Larger text can move a field description below its name. Rotate without
  closing the editor to keep your draft and search.
- **Save Entry** and confirmed deletions in a bibliography change the file
  directly. Existing keys stay fixed. If another editor changes the file,
  copy any unsaved text, cancel, then **Reload** before trying again.
  **Copy to notebook…** saves an independent citation without attachment
  paths. Later file edits leave that copy unchanged.
- In a bibliography entry, **Open Literature Note…** shows the Mac template
  choices in a centered dialog. The buttons wrap when space is tight.
  Choose **Literature Folder…** in Reference
  or pick a folder in Files on first use. Download its Org files first and
  select the folder again if access expires. Cancelling the folder picker
  returns to the template choices. With a folder selected, **Book / PDF Note**
  or **Video Note** creates a file if no note matches the citation in `ROAM_REFS`.
  Mobile opens an existing match unchanged, even after a rename, and edits
  it in the app. Keep the citation property when saving. If another editor
  changes the file, use **Share a copy** to preserve your draft before
  reopening. Duplicate matches must be resolved in Files.
- In a bibliography entry, **Study** uses the same matching rules as the Mac.
  Choose a notebook in **Link Notebook…**, then tap **Save Link**. Searching
  and rotating the device preserve your selection. If the keyboard covers
  most of the window, tap a result or **Done** to reveal the actions.
  **Change Link…** lets you pick another notebook or return to
  **Use Automatic Match**. Opening a match remembers the notebook and
  PDF in this library. These links are separate from
  notebook citation copies and are keyed by bibliography path and citation
  key. After moving a bibliography or importing a desktop library, you may
  need to link it again.
- Tap **Bibliography** in the document toolbar or document actions to
  view **Linked BibTeX**. The panel shows the title, file name and selectable
  source of each linked entry. It checks saved document links first and
  includes notebook-only links when the notebook has just one document.
  If none resolve, it looks for an exact PDF attachment path. Keep the
  bibliography open in **Reference** so iOS can use its Files permission.
  To edit a separate notebook copy, use **More notebook actions → Choose
  BibTeX citation**.
- In Reference, the primary **Study** button follows the Mac order. A local
  document opens with **Open PDF & Mind Map**. Otherwise a previously chosen
  PDF offers **Add PDF & Open Study**. With just a notebook, choose **Open
  Mind Map**. The three actions share one position. **Copy to notebook…**
  moves to its own row when space is tight so the link and PDF controls
  can stay together.
- **Open PDF & Mind Map** shows both panes when they fit.
  Automatic matching prefers the book’s own notebook. When the current
  notebook contains several books, the reader focuses on the selected
  book’s cards. Open the notebook from **Study** for the full map.
  Manually chosen notebook links take precedence.
  **Locate PDF…** lets Files grant access and copies
  the selected PDF into the library, adding it to the matched notebook
  when one is shown. Desktop attachment paths alone cannot grant iOS access.
- Saving a new **From PDF…** entry remembers the selected PDF locally when
  its provider allows it. **Add PDF & Open Study** imports it on demand.
  Use **Locate PDF…** if access expires. Deleting the entry clears its local
  PDF bookmark and current library link, leaving the PDF and notebook intact.
- Open **Document** to see the Mac folder hierarchy and covers.
  Videos show a poster frame when available. Audio and files
  without a preview show their format icon and title. The badge at the top
  right counts cards. The reader remembers your place and shows the page count.
  The centered button opens [selective OpenCloud sync](../docs/opencloud.md).
  A filled cloud marks a synced item. Choose **Stop Syncing** to keep a
  local copy or **Remove Download…** to release a verified download.
  The menu button extends into the gap below the title for easier tapping.
  During selection the floating toolbar replaces individual cover actions.
  Sort by title or recent opens. In wide windows use
  **Folder: All Documents** or the current folder name to jump to a folder.
  When the path fits, tap any parent in it to go back. In compact windows
  choose **Folder actions → Folders…** to browse the same hierarchy.
  Use **Folder actions** to create a subfolder, import a book here, or
  rename, move or delete the current folder. Moving the open folder takes
  you to its new parent. Deleting a folder moves its contents up one level.
  Importing a duplicate keeps its location.
- On an empty **Document** shelf, choose **Import Document / Media…**,
  **Create Folder** or **Try a sample PDF**. Inside an empty folder,
  choose **New Subfolder**, **Import to Folder…** or go back one level.
  These actions stack when the row would be too wide. Scroll to reach
  them in a short window or with large text. A search that finds no
  documents shows **No Documents Found**. Clear the search to return.
- **New Folder** and **New Subfolder** suggest a numbered name. Type to
  replace it or tap **Create** to accept it. Subfolder dialogs show the
  parent folder. Use **Rename Folder…** or **Rename…** below a cover to
  edit its name. The dialogs share the Mac layout and use shorter vertical
  gaps above the keyboard in short windows. Rotating keeps the draft.
  **Cancel** discards the edit. Return saves a nonblank name.
- Drag one or more PDFs, ebooks, audio or video files from Files onto the
  **Document** shelf. The accent border marks the drop area. Open a folder
  first to import there. New books appear in that folder and duplicates
  stay in their original folders. If a file cannot be read, the other files
  still import. Use **Import MarginNote 3…** for packages or backups.
- Tap **…** below a book or folder, then **Move to…** for a list of
  destinations. The checkmark shows the current location. In libraries
  with more than four folders, **Find a folder** searches the full path.
  The menu scrolls to fit short windows and keeps the current submenu
  through rotation. Rows have at least 44 points of touch height on iOS.
  Use **Select** to move books and folders together. Both single and batch
  moves leave the source shelf open. Selecting a folder and its contents
  preserves the nested structure. **Select All** and **Deselect All** affect
  the current results and preserve selections hidden by a search. Choose
  **Search documents** in the root folder menu or **Folder actions**
  to search all folders. These changes organize the library catalog and
  leave source filenames and notebook titles intact.
- Choose **Add to Study…** below a cover or select books and folders
  together and tap the book in the floating toolbar. Folders include
  their subfolders. Each book opens once, with directly selected books
  first. Choose an existing notebook or name a new one, then tap
  **Open in Study**. Cancel to keep your selection. On narrow screens
  the toolbar uses symbols and the notebook picker scrolls.
- Choose **Delete** below a book, or use **Select** and the red trash
  button for books and folders together. Review the confirmation,
  especially when search hides selected items. Only explicitly selected
  books lose their notes, bookmarks and review records. A notebook that
  loses its last book and has no remaining cards is removed. Unattached
  cards and notes on other books stay in their notebooks. Deleting a
  folder moves its remaining contents to the closest surviving parent.
  Source files are kept. This action cannot be undone.
- Choose **Move to Library…** below a cover, or use **Select** and
  **Move to…** for several books. Create a destination with **Library Tools… →
  New library** first. Books arrive at the top level. The source shelf stays
  open. Switch libraries to see the moved books.
  PDFs, media, reachable mobile PDF versions, bookmarks, card images, deck
  membership and review schedules travel with the books. Shared notebooks
  split by document. Unassigned cards in shared notebooks stay behind, and
  links across libraries are removed. Original import archives and shared
  image files stay in the source. Missing files or conflicts stop the move.
  The Mac and iOS pickers share a 460-point panel and a 152-point destination
  list. On iOS, the panel narrows to fit the window and rows have at least
  44 points of touch height. In short windows the instructions and destinations
  scroll together, keeping the title, Cancel and Move visible. Selecting a
  different destination clears an earlier conflict. If an original must stay
  behind, the summary lists the document, filename and reason.
- Search the shelf for indexed card text or tags across notebooks. Tap a
  match to open the card in its notebook. Use **Show more cards** for more
  results. Search uses the same word and prefix index as the Mac.
- In Continuous Scroll, reopening a PDF restores the reading position
  within the page. The Mac and mobile readers share the same page coordinates.
  Resizing a pane keeps the top of the passage in view, including the end
  of a page just above a page break. If a tall pane fits the entire
  document, the reader remembers where you were and returns there when
  the pane gets shorter. This works when you cancel a crop, too.
  Scrolling, zooming or jumping to a card or page takes priority.
- Tap the bookmark icon to save the current PDF page. Its adjacent arrow
  opens the Mac bookmarks panel inside the document pane. The list opens
  at the current page’s bookmark or the closest saved page, favoring the
  earlier one in a tie. Only the current page is highlighted. Each row shows
  a page number and a text preview when available. Tap a row to jump, use its
  trash button or swipe to remove it, or choose **Delete All Bookmarks** to
  clear the current document. Bookmarks travel with the database.
- Open **Table of contents** in the document toolbar to search chapter titles,
  expand nested headings, and jump to their original positions in the PDF.
  Opening the list expands the current heading’s parent groups and scrolls
  to it, even when multiple sections share a page. Clearing a search returns
  to that heading or the group you collapsed above it. Back and Forward
  revisit reading positions. Note counts apply to that section of the
  open document in the current notebook.
- Tap the document toolbar’s magnifying glass to search the current PDF.
  Matches appear as you type. The counter shows your position, and the up
  and down arrows wrap between the first and last result. Find sits above
  the document tabs and shares the Mac search layout. On iOS each button
  has a 44-point touch target. If a long counter would crowd the field,
  navigation moves to a second row until more space is available.
  In PDF Find and MindMap search, tap the magnifying glass beside your
  query or the space above or below the text to resume typing.
  Return advances and dismisses the keyboard so you can excerpt the
  selected match. Switching PDF tabs keeps the query and searches the
  new document. If it has fewer matches, Find selects its last match.
  If it has none, the document keeps its saved position. Close Find to
  clear the search. Returning to a tab restores the passage you left,
  even when the search moved within a single long page.
- When the top toolbar is shown, scroll or tap blank paper to show the page
  number at the bottom of the document (it stays hidden while the toolbar is
  hidden). Tap the number, press **⌘G**, or choose **Document Options →
  More document actions → Go to Page…** to jump. The arrows beside the menu
  entry move one page at a time. Press **⌘[** and **⌘]** on a hardware
  keyboard to revisit passages in that document. Continuous Scroll remembers
  the top of the passage when you leave it, including any scrolling after
  the jump. Single Page returns to the page. Each tab has its own history
  while the reader is open. VoiceOver also offers **Go to Page…** on the
  active document tab. Tap blank paper to deselect active text selections.
- **Hand / Drag** lets you scroll with one finger or touch and hold a word
  to select it. Choose **Text Excerpt** to start a drag at an exact character.
  **Select Area** beside Text Box starts at the beginning of the touched
  word and snaps the end to a line on release, like the Mac reader.
  Start on blank paper to scroll in either mode. Lift your finger to show
  the passage actions. Drag either blue handle to refine the selection
  before creating a card. These adjustments leave saved highlights and
  Undo history untouched. Switching document tabs restores **Hand / Drag**.
  In narrow panes, **More document actions** includes **Capture image
  excerpt**, **Draw on PDF**, **Text Box** and **Select Area**. Choosing a
  selection tool here brings it into view in the toolbar. **Document
  Options** also includes the page number visibility setting.
- Select text in a PDF to show the Mac passage actions, followed by
  **Excerpt** and **Use selection in card**. Both are also under **More
  document actions**. Search results work as selections. Share an annotated
  copy from **Document Options → More document actions**.
- The toolbar points to the end of a dragged selection or flips above its
  start when space is tight. It moves clear of the split divider and the
  **Restore Split View** button so you can tap the actions at either end.
  In a narrow pane, the actions wrap into
  groups so **Excerpt** and **Use selection in card** stay together.
  Swipe sideways if there is too little height for another row.
  Widen the pane to see the full row again. Rotating keeps an onscreen
  passage in view. If you already scrolled away, the reader keeps your
  current place instead. Each row has a 44-point touch height. Color
  buttons are 28 points wide. Icons use 31 points, shrinking to 28 when
  reducing the gaps keeps the actions on one row. Accessibility text
  sizes, VoiceOver, Switch Control and AssistiveTouch expand the buttons
  to at least 44 points wide.
- **Document Options** opens the Mac reader's 218-point menu from the
  ellipsis above the tabs. **View Mode** marks the current layout and lets
  you switch layouts directly from the document pane in Split View,
  Three View or Document Only. The menu stays inside the pane after a swap
  or resize. Rows are at least 32 points high on iOS and grow with text
  size. **More document actions** opens a scrollable list with a back
  button. When the study pane is hidden, **Notebook Settings** is also
  available in the main menu. The checkmark shows **Continuous Scroll**
  or **Single Page**. The choice applies across tabs in the open reader.
  Switching modes keeps the page and text selection. Returning to
  Continuous Scroll restores the same passage unless you navigated
  elsewhere in Single Page. In Continuous Scroll, rotating
  the device or resizing the reader keeps your place in the PDF, even if
  you have moved away from the selected card. The same panel imports PDF
  highlights and opens replacement, restore and redo previews. Restore
  and redo appear only when the corresponding version exists.
- Select a word by touch or use **Find** to open the passage toolbar beside
  the selection. Tap a color to create a highlighted card immediately. With
  a card selected, **As title**, **Add note** and **Merge** apply the text to
  that card. A selection inside a single existing highlight can use its card
  directly. **Emphasize** is available inside a saved highlight. The toolbar’s
  Undo and Redo buttons reverse these edits.
- Tap a saved highlight or rectangle excerpt to open its actions beside the
  passage. Swipe the strip to recolor the existing card, edit it, or delete it.
  For a card with several passages, **Delete Passage** removes the tapped
  passage and **Undo** restores it. Tap blank paper to dismiss the actions.
- To resize a saved text highlight, choose **Document Options → More document actions → Adjust Highlight** and
  select its passage, or select the card in split view. Drag either blue
  handle and lift your finger to save. Holding near a vertical edge scrolls
  the document. **Undo** restores the earlier range.
- Imported cards that store only the start and end of a PDF selection regain
  their highlights when the source opens. Selecting the card jumps to the
  passage. Adding another passage keeps the original anchored text.
- When a transferred card has only an excerpt and a page number, the reader
  highlights the text if it matches once on that page. Repeated or missing
  quotes keep their page link. The reader leaves timestamps and multi-passage
  cards alone. Opening the notebook preserves the original
  PDF and card. Adjusting the highlight or merging another passage saves
  the recovered location with the edit.
- An imported image card without a crop can also point to text in its
  original PDF. The reader checks the saved selection endpoints, or looks
  for a unique passage on the recorded page when endpoints are missing.
  The selected text must match the card’s excerpt exactly. Whole-page scans,
  corrected OCR that differs from the PDF, and image cards from reflowed
  EPUBs keep their page links. Resizing a recovered highlight preserves
  the card image.
- Select text inside a PDF card highlight and choose **Document Options → More document actions → Emphasize** to
  add the Mac’s dotted blue underline. When highlights overlap, choose the card
  that should own it. Tap a dotted line to see **Research** and **Delete Emphasis**
  beside that line. Overlapping marks let you choose a phrase before acting.
  Deleting emphasis keeps the underlying text highlight and card. The toolbar also
  offers Undo and Redo for the most recent emphasis edit. These marks belong to
  the notebook and leave the source PDF intact.
- To reuse selected text, choose **Document Options → More document actions → Use selection in card**. Choose
  **Passage** to add another highlight from the same PDF, or attach the first
  passage to an unassigned card. **Title** replaces the title and **Notes**
  appends text on any card in this notebook. Review the draft before saving.
- The card editor shows the full **Excerpt** between the title and
  comments. Scroll the card for longer excerpts. Tap a single excerpt
  to edit it directly. For a card with linked passages, tap the preview
  or **Passages** to edit, reorder or remove passages, or save and jump
  to a source page. **Done** returns to the draft. **Cancel** on
  the card discards the changes. Separately edited excerpt wording stays
  independent until you choose **Use passage text instead**. The source PDF
  stays unchanged.
- Choose the pen, highlighter or eraser in the document toolbar to draw
  directly on the open PDF. Swipe left across the tools in a narrow pane
  to reach the rest. The map stays visible in split view. Finish or cancel
  the draft before switching tabs or editing cards.
- Choose a color and width for the pen or translucent highlighter. Tap the
  active tool again to hide or show the palette. With a drawing tool
  selected, scroll or pinch with two fingers. In **Pencil only** mode on
  iPad, one finger can also scroll. **Hand / Drag** shows page arrows
  and a page number you can tap to jump.
- Choose **Text Box** beside the eraser, then tap the page to type a note.
  Pick a color and size and tap **Apply**. Drag the box to reposition it
  within the page. Tap it again to edit or delete it, even after saving.
  Only boxes created by MarginGraph can be edited here. Text and ink
  share one draft and the same Undo and Redo controls.
- **Text Excerpt**, **Capture area**, **Lasso Excerpt**, **Crop Excerpt**
  and **Select Area** stay available while drawing.
  If you have unsaved marks, choose **Save version** or **Discard
  changes** to switch tools, or **Keep drawing** to stay with the draft.
- **Eraser** removes whole MarginGraph strokes, including ones saved earlier.
  Other PDF marks and notebook highlights stay separate. Undo and redo work
  across pages while drawing. Tap the cross to cancel or the checkmark to
  save. Discarding a draft also restores any saved strokes you erased.
- **Save version** writes standard PDF ink and free-text annotations to a new local version shared
  by all notebooks using that book. Use **Document Options → Restore Previous PDF**
  to return to the earlier version, including on a rendered ebook.
  A new version clears the redo branch
  and needs space for another PDF. Rewriting a signed PDF can invalidate
  its signature. Encrypted PDFs and PDFs that prohibit comments are excluded.
- Ink and text boxes travel with the PDF in folder transfers and **Share highlighted PDF**.
  Use **Import PDF Highlights…** to turn a saved text box into a card.
  To put handwriting on a study card, save the marks and capture an image
  excerpt. Pen and marker strokes themselves do not create cards.
- When a newly imported PDF has supported annotations, **Turn into Cards**
  imports them into the current notebook or the book’s matching notebook.
  **Skip** keeps the PDF and its marks for later. On long scans, **Skip scan**
  does the same before the question appears. For a batch on the shelf,
  the app asks once per new marked PDF, then opens the last notebook you
  imported cards into. A duplicate or reconnected PDF skips this prompt.
  To select just a few marks, choose **Skip** and use the manual preview.
- Choose **Import PDF Highlights…** below a book on the Document shelf,
  press and hold its cover, or use **Document Options** in the reader.
  The shelf preview names the notebook you would reach by opening the book.
  If none matches, the app creates one only when you import. The reader
  always imports into the current notebook. The shelf opens the selected
  book in Study after a successful import.
- The preview lists highlights, underlines, strikeouts, squiggly marks
  and text notes. All new items start selected.
  Turn individual items off, or use **Deselect all** and pick just a few.
  Cancel leaves the notebook unchanged. Import keeps the source PDF intact.
  If the notebook changes during the preview, reopen it to review the
  latest annotations before importing.
- If two selected highlights are consecutive and use the same pen, **Import**
  offers **Merge Consecutive Notes** or **Keep Separate Cards**. Choose
  **One Native Note** for a continuous passage or **Several Highlighted Areas**
  for individually selectable regions on a single card. Deselecting a mark
  breaks the group. Canceling either question keeps the preview and selection.
- Markup uses individual marked regions when available, falling back to the
  enclosing rectangle. Colors use the Mac’s document-wide palette matching. Sticky notes
  and free text become page notes. Check the preview on rotated pages,
  scans and multi-column layouts. Annotation import only reads existing marks.
- Repeat scans skip matching regions and comments, including older single
  bounding boxes. Identical page notes on the same page are combined.
  The reader shows the card color in place of each imported mark. Unselected
  marks remain visible. New single and merged cards remember their original
  marks after you edit the comments, recolor the card or move its passage.
  When saving ink, replacing a PDF, restoring or redoing, the app checks
  for small differences in how the two files store the same mark. A unique
  match on the same page must have the same type and comment, with every
  edge within 0.01 PDF points. Ambiguous matches remain available to import.
  Deleting a card reveals those marks again and lets you reimport them.
  Older single cards rely on their original regions and comment to match.
- Tap a saved highlight to select its card without leaving the current page.
  When highlights overlap, tap the shared area again to select the next passage.
  After the last one, another tap returns to the first. **Document Options → More document actions → Cards on
  this page** also includes page notes and image excerpts. Opening a card
  from the map or outline brings its first highlighted line into view.
- For a PDF, use **Document Options → Replace PDF…** to switch the source in every
  notebook that uses the book. Choose a PDF in Files, compare pages, and tap
  either preview to zoom. **Use this PDF** commits the change. Page count,
  crop bounds and rotation must match. Check text alignment yourself because
  reordered or reflowed text can still pass those checks. Cards, bookmarks
  and reading positions keep their existing page coordinates. Ebook editions
  keep their original source, so **Replace PDF…** is unavailable for them.
- The same screen can restore earlier versions and redo a restore. Choosing
  a new replacement clears redo. Stored copies consume space. Exporting a
  library folder carries the reachable history in **Versions** alongside
  the active PDFs in **Sources**. A database-only snapshot contains no PDFs.
- For scanned pages and diagrams, tap the dashed rectangle in the document
  toolbar. Drag with one finger and lift to save an image card with the
  enclosed text and a link to the region on its source page. Use two fingers
  to scroll or pinch to zoom without leaving capture mode. Tap the rectangle
  again or choose **Hand / Drag** to finish. Undo and Redo reverse or restore
  a capture. When the excerpt matches selectable PDF text, drag a blue
  handle to change the highlighted words while keeping the original
  picture. **Undo** restores the earlier text and its page region. Scans
  without selectable text and excerpts with corrected wording keep their
  image actions without text handles.
- For an irregular shape, choose **Lasso Excerpt** beside the rectangle.
  Trace the area and lift to close it, or tap the corners and tap the first
  dot to finish. Switching tools cancels an unfinished outline. Only the
  enclosed image and text go on the card. The corners outside the loop stay
  transparent. Tap inside the outline to reopen its actions in Hand mode.
  Lasso excerpts keep their shape and have no text resize handles. This
  Mac build displays saved outlines. Older readers can use the bounding
  rectangle as the source location.
- Choose the lightning bolt **Crop Excerpt** beside the lasso or under
  **More document actions** to review an area before saving. Drag on the
  page, move the selection from inside it and drag a corner to resize.
  **Clear** starts over. **Select whole page** includes the entire page.
  Save the image directly or tap **Recognize text** to read it on this
  device. Enlarge the preview, correct the text and tap **Save**.
  The card links to the selected area, or to the page for a whole-page
  scan. Undo and Redo work for both. The PDF stays unchanged.
- On an existing image card, **Recognize text** lets you append to the excerpt
  or replace it. Tap **Apply**, then save the card. Cards with text show
  a compact preview above the excerpt. Tap **Expand image** to inspect
  the scan and **Collapse image** to return to the text. If recognition
  misses words, choose a supported language and tap **Recognize again**.
  Check reading order on multi-column pages. Smaller crops often help.
- In an audio or video notebook, **Excerpt 30s** saves the passage starting
  at the current playhead and stops at the end of the recording if sooner.
  In a narrow toolbar, look for the scissors and **30s**. Video excerpts
  include a poster frame when one is available. Select the card to replay
  its saved range. The book icon opens Bibliography. For a single timestamp,
  use **Document Options → Document actions → Add timestamp card**.
- Tap the audio or video title to switch documents. The list stays inside
  the document pane and follows tab order. Long titles wrap and the current
  document has a checkmark. Select it again to keep the current playhead and
  unfinished mark, or use **Manage Documents…** at the end of the list.
- Tap the video picture once to play or pause, just like clicking the
  picture on Mac. The notebook timeline stays visible below the video.
  Choose **Document Options → Full Screen Video** for Apple's playback
  controls. Tap **Done** to return to the same playback position and
  unfinished excerpt.
- Saving a media excerpt shows its MindMap card and action row. Tap a
  saved range to replay it, bring the card back into view and open its
  floating toolbar. Tap blank map paper to dismiss both sets of actions.
- Drag the media timeline to pause and scrub. Releasing inside a saved
  range keeps the playhead there. The five-second buttons skip without changing
  whether playback is paused. For a custom range, tap **Mark Excerpt**,
  move the playhead to the other end, then tap **Finish Excerpt**. The
  five-second transport buttons, clock, six playback speeds and excerpt
  action share one row below the filmstrip when they fit. In a tighter
  split, the checkmark and start time still finish the excerpt. The clock
  and speeds move below the buttons when needed. Resizing preserves the
  playback speed and any unfinished mark. In a short landscape window
  the recording artwork shrinks to keep the controls visible.
- **Notebook Settings → Three View (3-View)** places the Mac outline to the
  left of the map and document. Use its search box, color filter or fold
  controls to find a card. Selecting a row also selects its map card and
  opens the source passage. Drag the middle of the outline divider to resize
  it, or double-tap to restore 240 points. The sidebar fits when the usable
  width reaches 902 points. Narrowing the window hides it and widening the
  window restores its filter and width. On a phone, use **Toggle Outline**
  to see the outline. Choosing a result returns to the map. Tap the same
  row again to recenter the card after panning. **Split View (2-View)**,
  **MindMap Only** and **Document Only (1-View)** are available in the
  same menu.
- Selecting a map card brings its row into view in the Outline. In a
  narrow window, open the Outline to see the selected row. Filters and
  folds still limit which rows are shown. Tap blank paper to clear the
  selection without scrolling the open Outline back to the top.
- **Document** and **Study** share the last view mode you chose on this
  device, including after a restart. Before your first choice, the reader
  uses the space available to decide whether to show both panes. Rotation,
  resizing and opening a notebook without a document preserve your choice.
- In **Document Only**, tap an unmarked part of the PDF to show or hide
  the toolbar and tabs. Tap **Document Options** (•••) and choose a layout
  under **View Mode**. The controls stay available during Find, drawing
  and image capture, and while VoiceOver is enabled.
  With controls hidden, the page fills the screen from top to bottom.
  On iPhone, showing the toolbar leaves room for the camera above it.
  On iPad, the workspace uses the full height even with the toolbar open.
- On the shelves, a hardware keyboard lets you switch to Document (**⌘1**),
  Study (**⌘2**), Notes (**⌘3**), Review (**⌘4**) and Reference (**⌘5**).
  In Notes use **⌘F** to search and **Escape** to dismiss the active
  overlay. **⌘.** also dismisses the Notes actions menu.
- Inside the reader, press **⌘1** for Document Only, **⌘2** for
  Split View, **⌘3** for Three View or **⌘4** for MindMap Only. **⌥⌘O**
  toggles the outline. In a narrow Three View it switches between the
  map and the same searchable outline that appears beside a wide map.
  Notebooks without a document offer MindMap Only and the outline.
- In **Outline**, enter a word to find it in titles, passages, comments
  or tags. Start with **#** to search just the tags. Tap the filter beside
  search to limit results to one of the 16 card colors. **All Colors**
  removes the color filter and keeps your search. The list and Three View
  sidebar share both filters. Matching cards appear under their parents,
  even inside folded branches. Selecting a result temporarily opens its
  path on the map. Tapping blank paper deselects the card without closing
  the path. Changing or clearing the filter restores the saved folds.
- Long-press an **Outline** card to indent it under the previous sibling,
  outdent it after its parent, move it before the previous sibling or move
  it to the end of its sibling group. Undo and Redo in the top toolbar
  also apply to these moves. Commands that need a hidden sibling or would
  cross child maps are omitted. Use the Three View sidebar to work with
  parent relationships inferred from a child map's imported links.
  **Delete** asks for confirmation and keeps the card's children.
- On iPads that support multiple windows, choose **Notebook Settings →
  More notebook actions → Open in New Window** to open the same notebook
  and document at the current PDF page. Each window can navigate and undo
  its own edits. Saved card changes appear in the other reader when active.
  Two drafts can change different fields on one card. If they change the
  same field, the second draft stays open so you can copy your work before
  reopening the card. **Close Window** dismisses the new reader.
- A window wide enough for two 320-point panes opens like the Mac, with the
  mind map on the left and the document on the right. Each pane has its own
  44-point toolbar. The study toolbar provides Back, Undo, Redo, Outline,
  Edit Card, Share / Export, Org export, Search MindMap and Notebook Settings.
  The two study menus use the Mac’s 218-point width, with 32-point minimum
  rows for touch. They scroll in short panes and at larger text sizes.
  **Notebook Settings → More notebook actions** contains New card, Outline,
  pane controls, notebook management, links, documents and citations.
  Tap the arrow at the top of either secondary menu to go back.
  Undo and Redo stay visible when unavailable. The document toolbar provides
  rectangle, lasso and crop tools, ink, Text Box, Select Area, search,
  contents, bibliography, bookmarks, reading appearance
  for reflowable documents and Document Options. Tap the bookmark to mark
  the page or the adjacent arrow to open the list. The two pane toolbars
  use the Mac icon positions when space permits. Touch targets extend
  through the full toolbar height. Narrowing the pane reduces horizontal
  spacing first, then lets the annotation tools scroll independently.
  Widening it restores the complete row. The PDF uses a shadow-free half-point
  page break. Swapping panes moves each toolbar with its content.
  Drag anywhere on the divider capsule to resize, double-tap it for equal
  panes, or tap an arrow to collapse that side. The capsule sits 74% down
  the window as on Mac. In short landscape windows it stays below the
  document tabs and moves up to clear the map controls when possible.
  If the keyboard leaves less than 44 points below the tabs, the grip
  hides until space returns. Stacked panes use up and down arrows.
  In side-by-side layouts when collapsed to MindMap only, tap the tab on
  the collapsed edge or drag it inward to restore the previous split. In
  Document-only view, the edge restore pill stays hidden to avoid distraction. The MindMap grid
  follows the cards as you pan and zoom, using the same spacing as on Mac.
  Double-tap a card’s colored title strip to rename it in place. Tap **Done**
  to save or **Cancel** to discard the draft. The curved arrows undo and redo
  saved title edits. If the keyboard leaves little vertical space, the map
  gives the title more room and restores the zoom controls when editing ends.
  On a hardware keyboard, select a card and use the arrow keys to move
  through the visible map. Tab creates a child and Return creates a sibling.
  Type the title and press Return to save or Escape to cancel. Space opens
  the selected card, and Delete opens its confirmation dialog. Tapping the
  document returns keyboard control to the reader. With the notebook map
  visible, ⌘+ or ⌘= zooms in and ⌘− zooms out in 20% steps around the
  center of the map. ⌘0 restores 100%, like **Actual Size** on Mac.
  A new MindMap opens at the Mac reading scale, up to 150%. Small maps
  move or shrink when a card would land behind the overview or zoom and
  selection controls. For a large map, use **Fit map** to see every branch.
  When you type in PDF Find, a newly opened map fits the space above the
  keyboard. In a very short pane, the map temporarily hides its floating
  controls to keep the cards readable. Submit the search or close Find to
  bring back the controls and restore the original position and scale.
  Reopening a document restores the main MindMap’s last position and zoom.
  The visible map stays in place when you resize the split, swap panes or
  rotate the device, even when you have panned between distant cards.
  A document without a saved position uses the notebook’s position. Opening a
  link to a specific card takes you to that card.
  On iPad, hold Command while scrolling with a mouse or trackpad to zoom
  around the pointer. Scroll without a modifier to pan the map.
  Drag either MindMap scrollbar to move along one axis, or tap its
  track to jump. VoiceOver can adjust each scrollbar in 10% steps.
  The bars follow the cards and the current view, including blank paper
  you have panned into. The vertical track ends above the divider or
  restore tab. In stacked panes, the horizontal bar moves above the grip.
  Very short panes can omit the vertical bar. You can still pan the map
  or use the overview.
  Child-map titles are managed in **Mind maps**.
  Cards use the Mac title strip and full-width cream body. Excerpts and
  comments wrap in the body. Image cards show the crop and keep recognized
  text available in the editor. Double-tap blank map paper to open **New Note**,
  or long-press or secondary-click the paper and choose **New Note**.
  Enter a title or comment and save. The note belongs to the current map.
  Freeform uses the tapped position, and tree layout arranges it with the
  other roots. The curved arrows undo or redo creation.
  Narrow windows open the document first, with Back, Undo, Redo and a study
  pane button on that toolbar. Use the study button to return to the map or
  outline. **Notebook Settings → More notebook actions → Show document** stacks the panes when height
  permits. In the narrowest document panes, capture and ink are available
  under **Document Options → More document actions**.
- Switch documents with the tabs above the page. The down arrow lists open
  documents and marks the active one. **Manage** at the end of the tab bar
  opens the Mac document manager. Switch the active book, detach a book, or
  import a file. Detaching keeps the bookshelf copy and the notebook’s cards.
  Use **Add Document…** in the manager or **+** beside the tabs to search the
  library and attach a book. The manager also opens from **Notebook Settings
  → More notebook actions → Documents** when the tab bar is hidden. The
  tab row is 32 points tall, or 44 with accessibility text sizes. Tab
  and close buttons are at least 44 points wide. Two tabs share the
  available space. In a narrow pane, **Manage** becomes a sliders icon
  and the titles take priority over file icons. The down arrow opens a
  scrollable list inside the reader pane.
  Long titles wrap so you can tell similarly named volumes apart. If you
  scroll away from the active tab, select its checked title to bring it back
  into view. Removing an earlier tab also keeps the active tab visible.
- An empty MindMap starts with blank paper, as on Mac. Double-tap the
  paper to write a note. VoiceOver offers **New Note** on the empty canvas.
  In an empty Outline, **New card** opens the same editor as the notebook
  menu. With audio or video open, it pauses playback and captures the time.
- Tap a map card to show the floating toolbar. At 100% zoom, the blue buttons
  along the card’s bottom edge let you add a sibling, add a child, add the
  card to a review deck, add a comment, edit links and cycle the branch color.
  All six are available immediately after saving a media excerpt, even with
  the toolbar closed. If you zoom out or use larger accessibility controls,
  the row follows the bottom of the card at full touch size. Scroll the row
  horizontally in a narrow pane. Selecting a card keeps the canvas size fixed.
  When a tall card leaves just one row above it, the layers icon beside
  the toolbar opens the same map list, including **Main MindMap**. The
  map name returns when the toolbar has room or you clear the selection.
  Tap the pencil or tap the selected card again to edit. Tap empty space to hide
  the toolbar. With both panes visible, selection also jumps to the source.
  In Outline, the pencil edits a selection in split view and a tap opens
  the editor directly in a single pane.
- On the map, **New child** and **New sibling** open the new card’s title on
  the canvas. They inherit the source card’s document, page and color.
  Tap another card action to save the title and continue, or tap **Done**.
  The new card stays selected, so you can add the next sibling directly.
  **Cancel** discards the title edit. Undo can reverse the title and creation
  separately. If the keyboard leaves too little room, the controls return
  when the map has space again.
- The six swatches update the card and its PDF highlights immediately.
  In a narrow pane, tap the colored circle for the swatches. The editor has all 16 colors.
- **Undo Change Color** reverses a swatch tap on the map or a saved PDF
  highlight. **Undo Edit Card** reverses one save, including changes to
  comments, formatting, tags, passages, parent, links and deck membership.
  **Redo** reapplies that save. Saving an unchanged card keeps the current
  history. Review progress and unrelated edits are preserved.
- **Add to Review Deck** adds the note alone or its whole branch. Choose
  a deck, create one, or select a notebook to make a deck containing its
  current cards. Existing review progress is preserved.
- Deleting a note from the map or editor keeps its children. **Undo**
  selects the saved note again and restores its branch, links and deck
  memberships. Unsaved drafts are discarded. **Redo** removes the note
  again. If another edit conflicts with the operation, the notebook keeps
  the newer changes. While typing a title, Command-Z edits the text.
- The map uses the Mac grid and 16 card colors. Jumping to a card can center
  it even at the edge of the map. **Fit map** uses the visible cards and
  the current pane size. Like the Mac, it can enlarge a small map up to
  150% and aligns maps with more than 15 cards to the upper left. If the
  Mac zoom would leave cards outside the pane, Fit zooms out farther and
  centers the whole map. Fit keeps cards clear of the split handle,
  the Restore Split View button and the lower map controls. If a control
  sits over empty space between branches, the map keeps its zoom and
  position. Tap the percentage to return to 100%. An untouched opening view
  adapts when you show the document. Once you pan or zoom, resizing
  preserves your place on the map.
- Tap the magnifying glass in **Map** or press Command-F to search the
  current map. Choose **Title Only**, **Content Only** or **Title & Content**.
  Content includes notes, highlights, excerpt segments and tags. Use the
  arrows or the matching cards list to jump to a result and its source page.
  Orange marks the current match and blue marks other matches. Search
  temporarily opens folded paths. Closing it restores the saved folds.
  The Mac and mobile apps share the search bar and results list. On iOS,
  each search button has a 44-point touch target. If the controls would
  crowd the field, match navigation moves below it. Widen the pane to
  return to one row without losing the query or current match. The scope
  and results panels stay inside the map pane and scroll when space is tight.
  Each matching note you jump to has its usual card actions. If the
  keyboard leaves too little room for the match at your current zoom,
  the map temporarily hides the layer picker and floating controls
  so you can read the card. Tap a match arrow, choose a result or
  dismiss the keyboard to bring back card actions. In a short landscape
  pane, close search or rotate to portrait to restore the layer picker
  and zoom controls.
- **Drag** pans the map and lets you open individual cards. Choose
  **Select** to tap several cards or drag a rectangle across them.
  Tap a selected card to remove it or tap blank paper to clear the group.
  **Select all cards** includes cards beyond the screen in the current
  layer and skips folded descendants. **Copy selected cards** combines
  their note content in map order, with a blank line between cards.
  With a hardware keyboard, press **⌘A** to select all cards and **⌘C**
  to copy the selection and return to Drag. Press **Escape**, tap **Drag**
  or tap × to leave without copying. After using the document pane, tap
  the map to give it keyboard control again.
- The overview in the lower right shows the current map and outlines the
  visible area in blue. Tap or drag inside it to navigate. Use the × to
  hide it and the map icon to reopen it. VoiceOver offers four pan actions.
  In a landscape split, the Drag and Select buttons can sit above the zoom
  row to keep the overview in the lower right. A narrower pane lifts the
  overview above the controls if there is room below the center of the map.
  Otherwise, tap the map icon to open it. Very small panes hide the icon
  until the overview fits again. Closing it with × keeps it closed on resize.
  When a selected card or its toolbar needs the corner, the overview
  temporarily shrinks to the map icon. This also works when following a
  card link or choosing a PDF highlight. Tap the icon to use the overview
  immediately, or tap blank paper to clear the selection. If the card
  also covers the icon, pan the card away to reveal it.
- Choosing a saved PDF highlight reveals its card and the row of actions
  beneath it. The floating toolbar stays with the PDF passage. If you
  already have the document and map stacked, both panes stay open.
- Tap **More Note Actions** (•••) on the saved highlight toolbar or
  secondary-click a highlighted passage with a mouse or trackpad. You can
  copy the note content or title, edit the note, or delete it. For a note
  with multiple passages, **Delete Excerpt Segment** removes only the
  targeted passage after confirmation. **Undo** restores it. Tap anywhere
  outside the menu in the notebook or press ⌘. to dismiss it. The first tap
  leaves the underlying control alone. View shortcuts resume when the menu
  closes. Touch and hold text to select it as usual.
- The lower-left zoom controls use the Mac's 120.5 × 26 point capsule.
  Their touch areas are 44 points tall. Accessibility text sizes,
  VoiceOver, Switch Control and AssistiveTouch also expand each button
  to 44 points wide. Minus and plus zoom around the center in the same
  steps as on Mac. Tap the percentage to reset to 100% or the diagonal
  arrows to fit all visible cards. Pinch to zoom around your fingers.
- Drag the center grip and release to resize. Double-tap it to restore equal
  panes. VoiceOver users can adjust **Resize panes** or select **Equal panes**.
  **Notebook Settings → More notebook actions → Swap panes** changes the order. When both layouts fit,
  **Stack panes** or **Place panes side by side** changes the orientation. The app remembers
  the order, preferred layout and separate proportions for each layout.
- Choose **Hide document** or **Show document** in **More notebook actions** to
  expand the study pane or bring the document back. **Read** fills the window with the document.
  Map zoom and outline search stay in the open notebook when switching
  views. Pinch the map or use its zoom controls.
- In **Tree**, touch and hold a card, then drag it. Drop on the center
  of another card to become its child. A blue line at the top or bottom
  inserts the branch before or after that card. Drop on empty paper to
  return to the top level. Dropping beyond the last column starts a new
  column. The map opens the destination branch and follows the moved card.
  Keep the drag in the same map window. Dropping a branch onto itself
  or one of its children leaves the map and undo history unchanged.
  If you switch maps or the card layout changes during a drag, lift the
  card again before moving it.
  The curved arrows undo and redo moves while the notebook stays open.
  VoiceOver offers move up, move down, indent and outdent where applicable.
  Manual order takes precedence over source pages in the affected group.
  Mac and mobile read the same order from the library. Older versions
  ignore the extra order field. Use the + or − beside a branch to fold it
  or show its children. If you fold a branch containing the selected
  card, the map keeps its nearest visible parent in view.
- Open the layer menu at the top of the map (**Main MindMap** or the
  current layer name) and choose **Use freeform layout** to show saved
  positions. Open it again and choose **Move cards**. Drag a card, then
  tap **Done** to resume panning. The card and its connectors follow
  your finger. Each drop saves immediately. Tap a positioned card and
  choose **Reset position** below the map to clear its coordinates.
  The top toolbar's **Undo** and **Redo** apply to each drag and reset,
  even after you tap **Done**. You can also use **⌘Z** and **⇧⌘Z**.
  These moves share the notebook's edit history until you close it.
  **Use tree layout** in the same menu keeps the saved positions. The app
  remembers the view across notebooks. Overlapping cards are spaced apart
  on screen. The Mac tree uses positions as layout hints, so spacing can differ.
- In a card, open **Formatted notes** to type or select text and apply bold,
  italic, underline, strikethrough, font size changes, text color or a
  highlight. In narrow windows, tap **More formatting** (…) for the extra
  controls. With no selection, formatting applies to what you type next.
  The size shown is the first selected character’s size. The plus and minus
  buttons adjust each selected font by one point, keeping relative sizes.
  Tap **Apply** to update the draft and **Save** to
  store the card. Cancel inside the editor to discard that round of edits.
  The library keeps searchable text alongside Mac-compatible RTF.
- In a wide iPad window, edit styled text or tap a table cell directly in
  **Comments & Notes**. **Save** commits these edits with the rest of the
  card. On a narrow screen, open **Formatted notes** to edit the same
  content. This expanded editor also offers formatting controls on iPad.
  **Apply** returns to the card draft. Tables also appear in card
  previews, the outline, MindMap and review. Mobile preserves the original
  RTF when the note is opened and closed without edits.
- Embedded objects, unreadable RTF, table structures that UIKit cannot
  round-trip, and comments that no longer match the note open read-only. Applying edits combines supported
  fragments into one RTF block and may normalize fonts and spacing.
  Previews keep colored text and highlights together and adapt ordinary
  black text to the surrounding theme. Review reveals cloze answers as
  plain text when markup needs to be removed.
- Edit titles, excerpts, notes, tags, parents and colors. Fold branches,
  search the outline, and assign cards to decks.
- Tap the map name to open the layer list over the canvas. Choosing a layer
  fits it into the map pane and leaves the document visible in split view.
  Long lists scroll inside the pane. **Notebook Settings → More notebook actions → Mind maps** opens
  the searchable manager. Very small panes use that manager directly. The main map
  shows a title card for each child map. Tap it to enter, or use the arrow
  beside the map name to return. **Outline** spans the full notebook.
  Opening a card selects its map, keeping the current map for shared cards.
- **New MindMap Layer…** takes a name and one or more existing starting cards.
  Their descendants and imported branches follow them. The pencil beside
  a map lets you rename it, reorder starting cards, add branches or remove
  them. **Dissolve map** keeps the title card and all notes. Branches still
  used by another map remain there.
- New cards default to the active child map. Turn off **Include in** to
  skip adding a starting link. A card under an existing branch still belongs
  to that branch. Image captures also join the active map. Map titles use
  the Mac’s **Child Map** prefix and travel with library folder transfers.
  A title card without study content stays out of review unless enrolled.
- Open **Card links** in the card editor to see references in either
  direction. **Add link** searches other cards in the same notebook by
  text or tag. Give each reference a label and choose **Outgoing**
  (this card points to the other), **Incoming**, or **Both ways**.
- Tap **Done** to return to the draft, then **Save** to keep the changes.
  Canceling the card discards pending link changes. **Remove link** keeps
  both cards and their parent branches. **Save and open card** saves the
  draft and follows the reference, including its PDF or media position
  when available. Dashed arrows point toward the linked card. Two-way
  references have a head at each end, and overlapping references use separate
  lanes. As on Mac, selecting a card shows its explicit references. Inline
  text links stay visible between cards in the current map.
  Parent–child branches use the parent’s accent and keep the same line
  thickness when zooming. A folded branch ends in a short stem. In a
  crowded freeform layout its expand button moves to the corner if the
  usual touch target would cover a neighboring card.
- Hold and release a MindMap card, or secondary-click it, to open the Mac
  card actions. Edit the title or details, add the card to a review deck,
  copy its contents or link, choose a color, or delete the note. Moving
  your finger during the hold drags the branch in tree layout.
  The menu scrolls inside the map pane in short windows.
- **Edit Details…** opens the card editor. Its first six color swatches,
  title, comments, and tags follow the Mac layout. **Formatted notes**
  sits beside **Comments & Notes** and uses just the Aa icon when space
  is tight. **More colors** opens the extended mobile palette.
  You can add tags individually or enter
  several separated by commas and save. Scroll down for card links,
  review decks, and document actions. On iPadOS 18 and later, a regular
  window uses the Mac sheet dimensions when they fit. **Delete Note Card**
  fits below the tags on a plain card. Scroll for it on longer cards,
  such as those with images or excerpts. Compact windows
  use the available screen width. With a hardware keyboard, Return saves
  when no text field is active. While writing, Return starts a new line
  or adds the tag you typed. Escape or Command-period cancels the active
  editor. In **Formatted notes**, cancel returns to the card draft.
- Copy actions also appear in **Notebook Settings → More notebook actions → Copy from Card** and
  the outline row menu. **Copy Title** copies the stored title. **Copy
  Note Content** uses the excerpt, then notes, then title. **Copy Video
  Timestamp** copies the start time when the card has one.
- To link from another app, choose **Copy Notebook Link** from the notebook
  menu or **More notebook actions**. For a card, choose **Copy Deep Link** in
  its map or outline menu, its editor, or **More notebook actions** after selecting it.
  These URLs use the same `margin-graph://topic/<UUID>` and
  `margin-graph://note/<UUID>` formats as the Mac app.
- Open the matching library before following a link. A link contains an
  identifier only. It does not transfer the notebook or grant access.
  Card links select the card on its map, show its toolbar and action row,
  and temporarily reveal folded ancestors. Tap blank paper to clear the
  selection. Finish any open editor first. The latest waiting link opens
  when you dismiss the sheet.
- Emphasized passages in MindMap cards use the Mac’s heavier type and dotted
  blue underline. Tap a linked label to browse its notebook in a separate
  map. The preview opens the layer containing the linked card and reveals
  its folded parents. Use the map name above the canvas to switch layers
  or tap a child map card to enter it. **Find** searches titles across all
  layers in that notebook. Use **Select** to copy cards from the displayed
  layer. Switching layers and folding branches here leave the main map
  unchanged. **Center Linked Note** returns to the original target.
  **Close** returns to your place. **Open in Main MindMap**
  takes the reader to the selected card and its source. If you tap blank
  paper to clear the selection, **Open in Main MindMap** opens the original
  linked card, even after you browse another notebook in the preview.
- **Text links** in the card editor connects notes and excerpts to cards in
  any notebook in this library. Choose a notebook, search its cards, then
  rename the label or change its destination. **Copy card link** gives you Markdown to
  paste at a specific position. Save the card to keep edits.
- **Save and open linked card** follows MarginGraph and imported MarginNote
  links, including merged note fragments. For another notebook, close the
  destination card and use Back to return. Same-notebook text links also
  draw dashed map lines. Removing a text link leaves ordinary card links
  intact. Use **Formatted notes** to edit links in styled notes.
- **Review** opens on **Custom**, showing your manual and tag-based decks,
  including empty decks. Choose **Notebooks** for notebook study sets,
  **All** for nonempty decks and notebooks, or **Due** for sets with cards
  due now. Tap a populated cover or list row to review. When none are due, the
  whole set opens for practice, just like on Mac. Opening a set updates
  **Recent**. Only grading changes a card’s schedule. Closing restores the shelf search
  and refreshes the due counts. Sort by **Recent** or **Name**, search by
  title, or switch between grid and list without losing your search.
  The ellipsis opens a deck editor or its source notebook.
- **Review by Tag** (shown as **Tags** or a tag icon in narrower windows)
  lets you select existing tags or type a future tag such as `#Important`
  and tap **Add**. Tap **Save** to see one custom deck per tag. Existing
  matches across this library and newly tagged cards join automatically.
  Removing a tracked tag in the card’s Tags field removes the card from
  that deck only. Swiping to remove a card from its tag deck also clears
  the matching tag. The card keeps its review history and due date.
  Unchecking a tag in **Review by Tag** pauses automatic changes and keeps
  the deck and review progress. Rechecking it adds missed cards.
- **Select** lets you delete custom decks while keeping their notebook
  cards and schedules. **Select All** applies to visible custom decks.
  Changing the search or filter keeps earlier selections. The confirmation
  includes the number hidden from view. Choose **Done** to clear the selection.
- **New** opens the new deck for editing. **Manage decks** includes empty
  decks. Open a deck there to see due cards and its last review. **Add cards**
  lets you select across notebooks before saving. Search by text or tag and
  use **Select visible** for a batch. Tap a card to open its notebook and source. Swipe to remove
  it from the deck. Renaming
  or deleting a deck leaves notebook cards and schedules intact.
- Open **Review → Study schedule** to review all due cards once, even
  across overlapping decks. See new and returning cards, expand the next
  seven scheduled days, or search notebooks and decks. Sort by name or
  last review and filter to groups with due cards. Pull down to refresh.
  Choose **Notebook Settings → Review Flashcards** for one notebook.
  Study schedule, notebook review and **Review due cards** in a deck show
  **No cards due** when caught up. Choose **Review all cards early** there
  to start a practice session.
- On iPadOS 18 and later, review sheets use the Mac’s 680 × 560 point
  layout where it fits. Earlier versions use the system sheet size.
  On smaller screens or with larger text, scroll to see longer answers.
  Grades wrap when the labels and intervals need extra space. Rotating
  the device keeps the current card and whether its answer is visible.
- Brackets and cloze markup hide answers. Reveal the answer to see tags,
  source details and the interval for each grade. **Jump to PDF** or **Jump to Media**
  leaves review and selects the card in its editable notebook at the saved
  passage or timestamp. **Preview source** lets you inspect the source and
  return to the same question. Neither action grades the card.
- Grades now match the Mac. **Again** and **Hard** reset repetitions and
  schedule the card for the next day. **Good** and **Easy** count as recalled.
  Existing schedules stay intact until you grade a card. With a keyboard,
  use Space to reveal or mark Good and 1–4 to choose a grade in display order.
- **Undo last grade** restores the prior schedule and review date within
  this session. **Review Complete** shows the number reviewed, accuracy and
  the next due date. Expand **Grade details** for the count at each grade. When caught up, **Review all cards early**
  starts a new session. Any grades you give there change the schedule.
- Use **Share / Export → Export to Anki (TSV)…** in a notebook or **Share Anki TSV** in a deck for the same text export as
  on Mac. Skip the header on import and map Front, Back, Tags, SourceBook
  and Page. Enable HTML for line breaks. Images and schedules stay in
  MarginGraph.
- Open **Share / Export** for Markdown and OPML. Markdown, OPML and Anki files use the notebook title.
  Choose the Org button on the toolbar or **More export options → Share Org**.
  Under **More notebook actions → Choose BibTeX citation**,
  create an entry from the active document or open a bibliography in Files.
  The app reads PDF metadata and checks selected front and end pages locally,
  including text recognition for scanned pages. Review any suggested match.
  Choose **From ISBN…** to review a detected number or enter another one.
  **Look Up** checks the selected bibliography and open Reference tabs for
  a unique match before contacting Open Library. Opening the same file in
  both places counts it once. Save the draft to keep an independent copy
  in the notebook. The bibliography files and current tab stay unchanged.
- Choose **Add Entry…** to start from scratch. The Mac and mobile editors
  share the entry type, citation key and editable field rows. **Add Field**
  searches by name or description and accepts custom names. Rename a field
  on the left or remove it with the minus button. When space is tight or
  text is large, each name moves above its value. Rotating the device keeps
  your draft and field search. Check **BibTeX
  preview**, then choose **Save Entry** to keep a notebook copy for Org exports.
  The key remains editable on independent notebook copies.
  When the keyboard leaves little height in landscape, the picker moves
  its buttons beside search to keep matching fields visible.
  Reopen the citation to edit, clear or share a standalone `.bib` file.
  The copy expands bibliography macros, omits the original attachment field
  and travels with library transfers. Saving the notebook copy leaves the
  original bibliography unchanged.
- To write back, reopen the saved citation and tap **Update reference files**.
  Choose a writable UTF-8 `.bib` or `.bibtex` file in Files. Review the
  proposed entry and its current text, then append or save. The citation key
  identifies the entry. Filled notebook fields and the entry type are applied.
  Attachments, omitted fields, unchanged macros and unrelated entries stay intact.
  Changing the key can add a separate entry.
- **Choose Org folder** scans the selected folder’s top level for the citation
  key in the file’s Org-roam references. Download cloud notes first. Review
  the proposed note, then create it or save changes. Existing prose and IDs
  stay in place. Missing cards and tags are added. Duplicate matches and
  changes since preview require another review. Each write is a one-time
  action. **Share Org** still exports a complete standalone copy.

## Transfer an existing library

### Include books and card images

Use only trusted libraries. Transfers are independent copies and can contain
private notes, original file paths and retained import archives. Check free
space before copying a large collection. Keep the original until you have
verified the copy. These transfers do not merge changes.

**Mac to mobile** — From the repository, run the following with your working
MarginGraph database and a new destination folder.

```sh
python3 scripts/mobile-library.py pack "/path/to/MarginGraph.sqlite" "/path/to/Study copy"
```

The helper reads a consistent SQLite backup and copies available PDFs,
audio, video and referenced image files. It checks the adjacent Media and
MarginNotes.sqlite.files directories and the Mac app's media store first.
For a separate backup, add `--media "/path/to/MarginNotes.sqlite"` or
`--media "/path/to/MarginNotes.sqlite.files"`. Either form checks both
the database and its companion image folder. You can repeat the option.

Books already converted on Mac travel as fixed PDFs. The helper checks the
catalog PDF path and the active document-hash PDF in the adjacent Documents
folder or the Mac app's Documents store. For a custom conversion directory,
add `--documents "/path/to/Documents"`. Open unconverted books on Mac
before packing a catalog so its existing page references have a PDF.
For FictionBook, EPUB, Markdown, plain text, HTML, Safari Web Archive,
RTF, CBZ and Word (.docx), the helper also carries the original when
available. Legacy Word (.doc) files travel as rendered PDFs only.
If only the PDF arrived, import the matching original in Files to attach it by hash.
Restoring on Mac keeps the active PDF and puts the original beside it without
triggering automatic repagination. Independently rendered Mac and mobile
editions can have different page breaks.

When a snapshot or library folder contains a retained MarginNote package
with pending recovery, mobile restores matching formatted comments, assigned
tags and tag comments in the imported copy. Existing mobile libraries also
check for pending recovery when you open a notebook. The original snapshot
stays unchanged. Recovery needs temporary space for the package and its
notes database. An unreadable or ambiguous archive stays pending.

Completed recovery records are respected so opening a notebook again cannot
reapply tags you removed. If an older build already marked a shared document
as recovered before restoring every notebook, compare against the original
package in a separate library. Mobile preserves complex RTF for Mac editing.

When a loose image is missing, the helper also looks for its key in the
adjacent MarginNotes.sqlite and in the original package retained by the
library. Snapshot imports and folder transfers on iOS can recover images
embedded in the copied database or retained package. This works even
after tag recovery has finished. It preserves the current card and any
newer loose image. A snapshot alone cannot read a separate Mac backup.

If the library is already on your iPhone or iPad, open the notebook to
restore missing previews from its saved data. The map, outline, card
editor, review and text recognition share this recovery work. You can
also move a document or export a notebook before opening its cards.
Older images stored in binary property lists display without changing
the original files. If recovery fails, reopening the card tries again.

Check the folder transfer's missing-file count. Recovery needs the exact
image key, a matching book or notebook for retained packages, and one
notes database per package. Embedded and wrapped images larger than
64 MiB are skipped. If a backup is missing or damaged, keep the original
library and pack it again with the available image files.

Make the complete folder available in Files. Download cloud files first.
On the mobile shelf, open **Library Tools… → Import library folder** and select
the folder containing MarginGraph.sqlite, Sources and Media. Missing books
can still be attached individually with **Locate source**.

**Mobile to mobile** — Choose **Library Tools… → Export library with files**,
select a destination in Files, and import the resulting MarginGraph folder
on the other device. The app reports unavailable files, including historical PDFs.

If you imported MarginNote files on mobile, choose **Without original imports**
for the working library or **Include original imports** to keep the original
inputs too. Both choices keep current edits, books and card images. The
second can also include older private notes, deleted content and attachments
from every import. Allow additional space for those complete files.
This choice applies only to separate mobile imports. Archives already
embedded in the database travel with either option.

Keep the **Original** directory and **Originals.json** together when included.
Import verifies each listed file before opening the library. If a listed file
is missing or has changed, copy the complete folder again.

**Mobile to Mac** — Copy the exported folder to the Mac and restore it to a
new permanent location. The helper updates paths in the new database for
the included books. Keep the restored directory in place and open it or its
MarginGraph.sqlite through Manage Libraries. The Mac keeps the shelf folders
from mobile. Missing sources retain their previous paths and may need relinking.

```sh
python3 scripts/mobile-library.py restore "/path/to/MarginGraph-export" "/path/to/Restored study"
```

Restore keeps any included original imports alongside the Mac library.
To take them back to mobile, explicitly include them when packing the restored
library. The helper copies only the files listed in Originals.json.

```sh
python3 scripts/mobile-library.py pack "/path/to/Restored study/MarginGraph.sqlite" "/path/to/Full copy" --include-originals
```

### Import MarginNote 3 directly

Choose **Share / Export → Import MarginNote 3…** in a notebook, or use
the same action under **Add** on the shelf. In the shelf library menu,
choose **Open MarginNote Database or Backup…**.
Choose **Current Library** or **New Library**, then select a trusted
`.marginpkg`, a `.marginbackupall` folder package, a ZIP-based backup
or a standalone `.marginnotes` or MarginNote `.sqlite` file in Files.
Select the whole package, including the nested books and attachments.
Each backup must contain one notes database. The first Xcode build
resolves ZIPFoundation 0.9.20. Imports run locally.

**Current Library** adds new notebooks and checks each existing match by
ID first, then by title. Review the local and incoming card counts and
choose **Merge** or **Replace** for each match. Merge keeps other local
cards and applies incoming versions of matching cards and review records.
Replace removes the existing notebook, including local edits, deck
memberships and review history, before importing its replacement. Confirm
replacement only if you want to lose those changes. Cancel leaves the
library unchanged. All notebook decisions apply together.

Mobile reuses matching source files and keeps distinct books with the same
title separate. If identities conflict or notebook titles are ambiguous,
use **New Library** to inspect the package independently. A single imported
notebook opens in the reader. Use Libraries to switch between libraries.

Mobile reads the same cards, hierarchy, links,
tags, formatted comments and review data as the Mac importer. Bundled PDFs,
EPUBs, supported videos and available card images are copied into mobile storage.
Use **Locate source** for a missing book. A standalone database cannot grant
access to other files named in its records.

For an EPUB, Mobile keeps the original and renders a local edition for
reading. Use **Reading Appearance…** to change the typography. Importing
the same EPUB into the current library keeps its existing pagination.
On import, Mobile searches that edition for each EPUB excerpt. A unique
match lets you jump from a card to its passage, even across a page break.
For image cards, matching text identifies a page only. Repeated or missing
quotes stay readable on their cards without a guessed jump location.
PDF highlights in the same notebook keep their original page locations.

If a copied image goes missing, opening its card, moving its book or
exporting the library can restore it from an original kept on this device.
Mobile matches the original note ID and checks the PNG against the
SHA-256 stored on the current card. It can use embedded images and files
inside the ZIP. It skips other revisions if their image bytes differ.
Existing image files, your edits and the originals stay untouched.
Recovery can fail if an image was never imported, the original is missing
or the system converts it to different PNG bytes.

**Library Tools… → Share original MarginNote file** returns an imported
file byte for byte. For a folder package, it returns a `.marginbackupall.zip`
snapshot of the files and their relative paths. Use **Import MarginNote 3…**
to open that ZIP on another device. If several files were imported, select the original from the
submenu. Originals exclude subsequent edits. Use **Export library with files**
and **Include original imports** to transfer both together. Allow space
for the retained input, unpacked contents and working database.

### Export edits to MarginNote 3

Choose **Export to MarginNote Package (.marginpkg)…** from a book or folder
menu, or use the current folder’s actions. A folder includes its subfolders.
These exports include cards for the selected books and unanchored notes from
their notebooks. To include every linked book in a notebook, use the same
command under **Share / Export → More export options**. Choose **Save to Files** in the share sheet.

When you export a **single book** imported from a one-book `.marginpkg`,
Mobile can return the exact original bytes, including native settings
and attachments. It verifies the saved original, source file, notebook
contents, cards and links. Reading, panning and zooming preserve this
option. Eligible Mac library transfers can use their retained package
too. Mobile keeps a small verification record for new imports alongside
the catalog. It stores the original only once on the device.

Mobile rebuilds the package for edited content, hidden page numbers,
merged imports, folder or notebook exports, and older mobile imports
without a verification record. If you need an older original regardless
of edits, use **Library Tools… → Share original MarginNote file**.

A rebuilt package includes current PDFs, original EPUBs or supported videos, highlights,
card images, map branches, tags and matching formatted comments. Relink
missing sources before exporting. Colors use the nearest available native
palette entry. Keep a full library export for review history, decks, reference
links, PDF revision history and other MarginGraph data. The original file
remains available separately. Reopening generated files in MarginGraph is
tested. Compatibility with the MarginNote app still needs direct verification.

An EPUB export requires the original book. The package omits the locally
rendered PDF and its page coordinates. Keep a full library export to
preserve the exact layout and page selections.

### Transfer only the database

Use a **trusted standalone snapshot**. On the Mac, SQLite's backup command
includes committed changes in the write-ahead log. Pick a fresh output path.

```sh
sqlite3 -readonly "/path/to/MarginGraph.sqlite" ".backup '/path/to/mobile-copy.sqlite'"
```

Make the snapshot available in Files. In the shelf's library menu, choose
**Library Tools… → Import SQLite snapshot**. This creates a separate local library. Open a
notebook and use **Locate source** to attach the same edition of the PDF
or the original media. Files are copied into the app sandbox. Allow space
for the database and copies. Switch libraries from the same menu.

Sharing a database exports a new SQLite snapshot. Keep the source files
separately. The database can contain private notes, paths and retained
import archives. Mobile paths may need relinking elsewhere. Never overwrite
a live Mac library with a snapshot. Snapshot import is separate from selective OpenCloud sync.

Choose **Hide Page Numbers** on the document toolbar or under **Document
Options → More document actions** to hide recognized printed footers for
the current PDF. This also filters text selections,
new excerpts and annotated PDF shares. Existing anchored excerpts are cleaned
as one undoable change. Use **Share PDF without page numbers** for a reading
copy or **Share original PDF** for the source. MarginNote package exports honor
the setting for each included PDF.

## Scope

The mobile target compiles shared database, model, layout, review and
export sources directly. Use the Mac for
other ebook formats and complex rich text containing embedded objects. Mobile supports automatic and freeform
maps with reference lines. External media assets embedded in desktop
cards are not transferred by copying the database alone.

## Tests

Run `python3 scripts/test_mobile_library.py` for the Mac transfer helper.
Run the scheme's tests on an iPhone and an iPad simulator before a device.
The shared scheme's Test action uses `-isolatedStudyTest` for the hosted
tests. Run still opens the normal library. Tests for recent libraries,
startup and restoration write to temporary preference suites and remove
them after each test.

Use the large notebook for shelf, reader and map performance checks on
both simulators. The shelf menu and selection tests, overlapping highlight
test and split-view benchmark use `-largeStudy` to generate a 441-page
PDF with 564 annotated cards, including two at the same location and an
unmarked tail. The focused editing, deletion and review tests keep small
fixtures where they require a particular number of cards or pages.

For `testLargeNotebookSplit` and `testLargeNotebookTitleAtLowZoom`,
the isolated Debug simulator also looks in
its app data container under `Documents/LargeStudy` for a local copy of
`book.pdf` and a standalone `book.sqlite` (checkpointed, DELETE journal
mode). Use one root-level PDF with at least 400 pages and 500 cards in
the snapshot. The split test opens a disposable copy and times the shelf tap
and map selection, including XCTest overhead. The title test double-taps
an unselected header near 35% zoom, checks the inline field, cancels and
repeats on the selected card. An absent directory uses
the generated notebook. Remove the input folder after testing. Keep books,
catalogs and results containing personal notes out of version control.

For touch feedback on a device, launch with `-measureCardFeedback` and
capture the app console. Tap unselected cards in the split view. Compare
each `Card feedback ms` line with the final selected card and check for
missing samples. The probe uses the touch timestamp and the first display
refresh after submission that reports the dashed path in the presentation
layer. It estimates when the outline appears. It does not measure hardware
pixel latency, the later PDF jump, or when XCTest considers the app idle.

For a linked card in split view, the same probe prints `Card selection ms`.
`press` measures the gesture duration. The remaining times start at release.
`navigation` records when the app submits the passage jump. `toolbar` and
`viewport` sample the first display refresh showing the toolbar marker and
the destination line in the PDF scroll viewport. A missing result is -1.
Check the rendered text separately because PDFKit may still be drawing tiles.
Test both titles and bodies, verify the intended card and passage, and use
an isolated notebook for double-tap editing. Include the first tap after
opening, a zoomed-out map with many visible cards, and a zoom where the
action row fits inside the card. Report each zoom separately. Check the
final selection and both sets of controls after the map recenters.

In the split reader, tapping a card linked to the current PDF updates the
scroll position and navigation history immediately. The action overlay can
draw independently for the first frame. The map then applies selection and
lays out the inline row. A subsequent tap or toolbar action finishes that
selection first. Search, editing and switching documents use the regular
reader path.

In the other direction, the first tap on a saved PDF highlight selects
its card immediately. A double tap on the highlight toggles between twice
the fitted scale and fit without advancing a second time. Separate taps
on overlapping passages cycle in notebook order.

After the PDF settles, the reader prepares nearby rows in small batches.
It considers up to 16 distinct targets and keeps at most 96 extra rows.
On a tap, the reader centers the paper and submits the selection, visible
neighbors and actions together. It records the selection after the first
display updates. A second tap or toolbar action commits any pending
selection first.

Immediately after a fast scroll, some rows may still be missing. Touching
one unambiguous highlight starts preparing the target and drawing nearby
plain text cards off the main thread. If at most four cards need full
controls, they can load together during the touch. Only a completed tap
selects a card. The selected card gets its normal controls.

For up to 48 missing rows, plain neighbors use native controls in the map
scroll view. Each one displays the rendered excerpt, accepts selection,
uses the measured header for title editing and provides the same branch
drag as the regular row. A gesture in progress holds the control in
place until it ends. The reader then returns to the regular SwiftUI rows.
Links, media, formatted passages and fold controls use their regular views.
VoiceOver, Switch Control and AssistiveTouch keep the full card views.
The lower action row uses the Mac's 220 × 27 canvas points at every
zoom. The buttons, gaps and corner mark scale with the card. At 35%
the whole row measures 77 × 9.45 points. Zoom in for larger targets.
The Merge icon occupies the Mac slot and is disabled on iOS. Direct taps
put the row inside the selected border. PDF jumps display the same row
without moving the surrounding cards. On a tall excerpt it stays above
the zoom controls. A row wider than the pane scales down to fit.
A folded card or another map needs the normal reveal and layout pass.

For PDF-to-map timing, start at finger lift. On each display refresh, check
that the selected card's center is inside the pane, every intersecting row
is at its expected position, and the map action row and saved passage
controls are visible together. Verify the card and passage IDs separately.
Include nearby and offscreen targets, tall cards and several map scales.
Test double-tap zoom on a highlight and repeat independent taps on an
overlap through wraparound. Report any misses of the 100 ms target.
For fast scrolling, record the time from the last scroll offset change
to finger lift and check whether the target and neighbors were already
mounted. Check the visible part of each new control with scroll-view hit
testing. Require the enabled tap and double-tap recognizers, drag interaction
and current reader callbacks on the same refresh. Count a rendered image
alone as a miss. Report cold results separately. XCTest's wait for idle includes
later work and can allow the cache to fill before a scripted tap.

The debug fixture starts with an in-memory database. It stores sample files and secondary libraries
in `tmp/MarginGraph-UITests` and uses a separate suite for library preferences.
The next isolated launch clears both, even if the previous test was interrupted.
Other windows in the same process share the fixture. Normal launches keep
their libraries in Application Support. Animations are disabled only for the
fixture. Hosted tests cover selective PDF
annotation import and export, replacement history, reconnecting sources, review scheduling, text exports,
audio timestamps, image crops, on-device text recognition, portable folder transfers, deck membership and
Anki export, folder moves and formatted notes. Normal launches open the persistent local library.

```sh
xcodebuild -project iOS/MarginGraph.xcodeproj -scheme MarginGraph \
  -destination 'platform=iOS Simulator,name=iPhone 16' -parallel-testing-enabled NO test
xcodebuild -project iOS/MarginGraph.xcodeproj -scheme MarginGraph \
  -destination 'platform=iOS Simulator,name=iPad mini (A17 Pro)' -parallel-testing-enabled NO test
```
