# OpenCloud sync

## Connect a device

Use a dedicated OpenCloud user and an existing HTTPS WebDAV folder. The
Docker Compose installer in `setup_lnx_unx/packages/opencloud` creates the
`margin-graph` account and a folder of the same name. Connect from the
same LAN. Allow MarginGraph to access the local network if prompted.

### Copy a saved connection to another device

1. On a connected Mac, iPhone or iPad, open **Document → OpenCloud →
   Account → Export Connection…**. Choose and confirm a transfer password
   of at least 12 characters. Choose **Save File…**.
2. Transfer the encrypted JSON file privately, for example via AirDrop.
   Keep the password separate. If you forget it, export again.
3. On the receiving device, open **Document → OpenCloud**. If already
   connected, choose **Account**. Choose **Import Connection…**, select
   the file, enter the transfer password and choose **Unlock**.
4. Check the WebDAV folder, username and certificate fingerprint before
   choosing **Connect**. This verifies the connection and saves it in
   the device Keychain. Delete the transfer file when finished.

Export uses the saved account, including its app token. Unsaved edits,
library selections, books and sync history stay on the source device.
Revoking the shared token affects both devices. To revoke credentials
independently, issue a separate token per device instead.

### Create a separate connection

On the Mac, run this from the MarginGraph checkout for each device.

```sh
python3 scripts/opencloud-profile.py --host daily --name My-iPad
```

The script uses SSH to read the deployed certificate and issue a one-year
app token. It prints the path to a private JSON file in
`~/Library/Application Support/MarginGraph/Connections`. Use a different
name for each device. Transfer the file privately, for example via AirDrop.
Treat the file as a password. Only import profiles you trust.

1. Choose **Document → cloud → Import Connection…**. Select the JSON,
   review the host and username, then choose **Connect**.
2. Delete the transferred profile and the Mac copy after connecting.
   The app keeps credentials in the device Keychain. Use **Account** to
   replace an expired token, update a certificate pin or disconnect.
   Disconnecting leaves both copies and the device's selections in place.
3. To connect manually, enter the complete WebDAV folder URL, username
   and app token. For a private certificate supply its SHA-256 fingerprint,
   obtained over a trusted channel. With public HTTPS you can leave it
   blank. The app rejects redirects. Check Local Network permissions and
   name resolution if the service works in Terminal but the app times out.

## Choose a cloud library

Use one connection per device. Point it at the common WebDAV root, for
example `https://daily.local:9200/remote.php/dav/files/margin-graph/margin-graph/`.
Each cloud library has its own subfolder, such as `main/` or `testing/`.

1. Open the local library on the Mac, iPhone or iPad. In **Document**,
   open the cloud button. **Choose Cloud Library** lists existing folders.
   **Recommended** means the folder matches the local display name,
   ignoring case. On iPhone and iPad the built-in and default libraries
   and libraries named `main` prefer an existing `main/` folder. An explicit
   named choice takes precedence. A library named `testing` stays separate.
2. Choose the matching folder or enter a name under **Create New Cloud
   Library** and choose **Create & Use**. Use **Refresh** to find folders
   another device created. Opening the panel from an item brings you back
   to that item after you choose the folder.
3. On each other device, open a separate local library for the same
   collection and select the same cloud folder. Use **Cloud Only** to
   choose downloads. Repeat for each local library. Renaming a local
   library leaves its binding intact.

The **Cloud Library** bar identifies the active folder. **Switch…** changes
the binding for this local library. Each folder keeps its own subscriptions,
catalog, merge history and downloaded bibliography. Switching keeps local
files and remote copies. Returning to a folder resumes its selections.
The local database still contains your existing items, so keep separate
local libraries for separate collections. Selecting an item for sync
shares it with the currently displayed folder.

Books, notebooks, decks, bibliography entries and Zettel vaults sync only
within the chosen cloud library. Even the same citation key or vault ID
in another folder has a separate history. Selecting the Zettel vault
syncs all notes, project outlines, embedded images and Zettel review
schedules in the local library. Enroll a note with **Add to Review**.
Sync the vault after rating it so other devices see the next due date.

When a notebook references an image missing locally, **Sync Now** looks
for a matching copy in the selected cloud library and checks its SHA-256
digest before restoring it. If the error names a notebook and image,
sync the device holding the original or restore the image from backup.
Sync preserves the reference and rejects a corrupt download.

Reserve `main` for personal use. Agent tests use the built-in `testing`
library and its matching `testing/` folder or isolated disposable fixtures.

### Existing single-folder installations

On iPhone and iPad, old **Root (Legacy)** bindings use the existing
`main/` folder on the next successful connection, except for `testing`.
If no matching default is available, choose a named folder. Local files
stay on the device. The app uses the named folder’s subscriptions and
merge history, so select any items previously synced only in Legacy.

On Mac, a local library with an existing root-level `subscriptions.json`
keeps **Root (Legacy)** on upgrade. Its selections, merge bases and downloads
stay in place without a new download. New devices see this option only
if the root contains legacy sync objects. Choose it explicitly to join
that older collection. Switching to a named folder leaves the old
collection intact. Unbound libraries do no background sync.

## Choose what to sync

- Use the arrow under a cover and choose **Sync to Cloud**. Each local
  library has separate selections. Connecting to a new library fetches
  the catalog and leaves its contents in the cloud until selected.
- A folder includes nested folders, books and linked notebooks. A book
  includes related notebooks and their cards. Other books referenced by
  those notebooks need their own selection. Selecting a notebook alone
  sends its cards and images. Select the source book to read its PDF.
- A deck includes its membership, review data and **all cards in the
  notebooks containing its members**. Check the scope before sharing.
- In **Reference**, select an entry and choose **OpenCloud…**. Entries
  are keyed by citation key across this cloud folder. Use unique keys.
  The local BibTeX `file` field stays private. A downloaded entry goes
  into `OpenCloud.bib`. External bibliography files must stay accessible.
  If a file moves, stop syncing the entry and select it again in its new file.
- When a document and its linked notebooks share a title, use **Show
  notebooks** under the document to manage each notebook separately.
  A short identifier distinguishes the notebooks. Blank names and the
  legacy placeholder `(null)` appear as **Untitled Notebook** with a
  stable identifier. This leaves saved titles and links unchanged.
- On another device, open the cloud in **Document**, select **Cloud Only**
  and choose **Download & Sync**. The filled cloud marks a successful
  sync. An orange warning means the selection needs attention. Open
  the panel for the last sync time and any error.
- Leave the book open. MarginGraph checks for saved changes about every
  30 seconds while running on Mac or in the foreground on iPhone and iPad.
  A remote map position does not move your open view. Use **Sync Now**
  for an immediate check before switching devices.
- iOS requests time for a final sync on leaving the app and schedules
  background refresh. iOS controls when it runs. Changes saved offline
  or while the account is inaccessible retry on the next successful sync.

## Check sync health

Open **OpenCloud → Sync health** to see the active space, last successful
sync, verified, pending and cloud-only counts, and the last twelve events
in this session. **Verify Local Integrity** checks SQLite and re-reads the
selected local files, including notebook images. It reports missing data
and changes since the last sync. This check runs offline. Use **Sync Now**
to contact the server.

Turn on **Smart Auto-Sync** for this library to check saved changes after
two quiet seconds. Typing postpones automatic work. Regular checks still
run every 30 seconds. Low Power Mode pauses automatic checks. On iPhone
and iPad, **Automatic sync on Wi-Fi only** restricts automatic transfers
to Wi-Fi. You can still choose **Sync Now** over cellular.

An orange dot on the cloud button signals a pending comparison. Open
**Conflicts** to inspect competing titles and overlapping changes to
notes, excerpts, comments or highlights. **Keep Mine** and **Keep Other**
select one side. **Merge Manually** starts with the merged text and lets
you edit it. Changes apply to that field alone and travel on the next
sync. If you edited the field again, the app keeps the newer edit and
refuses to overwrite it. A pending comparison survives a restart.

### Check a download on another device

1. Confirm the same named cloud library on both devices. Sync the source
   device and check that the selection has finished. For a folder, this
   includes the linked notebooks and their images.
2. On the receiving device choose **Download & Sync** for the document.
   Expanding **Show notebooks** reveals the related notebooks without
   requiring another copy of the book. An EPUB can arrive as its original
   source before the local reading edition is ready.
3. On iPhone or iPad, pull down from the top of a bound Document, Study
   or Review shelf to check for changes. This runs a manual sync for the
   current selections. It does not subscribe every visible row.
4. Run **Verify Local Integrity** on the receiving device. Open the
   notebook to check its image cards. If a file is missing, keep the
   source copy and sync it again before removing any downloads.

Review settings travel with the relevant notebook, deck or Notes vault.
Older schedules keep their due dates. The default scheduler remains SM-2
until you choose FSRS. A bookmark added by swiping in Notes travels as
the `bookmark` tag with its note or Study card.

## Upload a whole library from the Mac

Quit MarginGraph and keep the source library and its files available until
the upload finishes. Run the following from the checkout, using the same
SQLite path and WebDAV account that the app uses. Choose a dedicated named
space. This command selects **all** readable items, including the entire
Zettel vault, for continued sync on this Mac.

```sh
swift build --product margingraph-org-sync
.build/debug/margingraph-org-sync cloud-upload \
  --db "/path/to/MarginGraph.sqlite" --space "Library name" \
  --bib "/path/to/refs.bib" --batch-size 10 --skip-missing-files --json
```

- The default Keychain service is `com.broliang.MarginGraph.OpenCloud`
  with account `WebDAV`. Override it with `--keychain-service <service>`
  or supply `--profile <private-json-path>`. A profile does not update
  Keychain. Connect the app to that same account to see the binding.
- Omit `--bib` to leave external references out of the upload. Citation
  keys must be unique. The local BibTeX `file` field stays private.
- By default an unreadable document stops the upload during preflight.
  With `--skip-missing-files`, the summary lists those paths under
  `skippedMissingFiles`. Related notebooks still upload. Restore the files
  and rerun to include the books. For a missing notebook image,
  the uploader checks for a verified copy in the same cloud library.
  If none is available, restore the image before retrying. The read-only
  uploader does not repair the local notebook.
- Progress goes to stderr. With `--json`, stdout contains the summary.
  Counts refer to catalog items, so all Zettel notes count as one vault.
  The command exits nonzero on failure. A failed batch and remaining
  items count as unfinished. Rerun with the same arguments to resume.
- The uploader opens SQLite read-only. It never migrates the source or
  applies remote edits. It creates the named folder if necessary, saves
  the app's binding, and publishes the writer catalog after each batch
  of ten new or changed items by default. If a peer has unmerged changes
  to an item, reconcile them in the app before resuming. Avoid running
  the app or a second uploader against this library during the upload.

Each new asset is read back and checked against its SHA-256 digest.
Allow temporary disk space for the largest single file during upload.
A resumed run checks the catalog, local merge bases and object listing.
It reuses unchanged file digests and does not redownload verified assets.
In the app, the OpenCloud panel shows the current phase, completed items
and active title while syncing. A single large file can take time before
the item count advances.

## Finish a book

**Stop Syncing** keeps the local copy. Items included by another active
selection can remain active. Stopping a specific child excludes it on this
device until explicitly selected again. **Remove Download…** checks the
latest cloud contents and uploads any outstanding local edits before
removing a download and unshared dependencies. It requires connectivity.
Shared notebooks stay when another local book or deck needs them.
Original imports have no automatic removal action. Sync them, stop syncing,
then use the usual local library controls if you want to delete them.
Check other subscriptions before deleting shared cards. Ordinary edits to
a still-synced notebook, including card deletions, propagate to other devices.

## Storage and conflict handling

OpenCloud stores content-addressed files and one catalog per writing
library. Keep the managed folder private. The server can read its contents.
Never rename or prune individual objects. The client sends no WebDAV
DELETE requests. Old immutable revisions accumulate as changes are made.
Back up both the OpenCloud host's local configuration and metadata and
the corresponding mounted blob storage together. Keep an independent
backup of the source libraries as well.

MarginGraph merges Automerge histories on the devices. Starting with
build 475, each card title edit saves one complete title. If two devices
rename the same card offline, Automerge deterministically shows one
complete version on every device. It does not use the devices' clocks
to choose the winner. Both versions remain in the notebook history.
The app has no history browser. To inspect concurrent titles in an
Automerge notebook, use `getAll` on the root key `card.<UUID>.title`.
After a later rename, use `getAllAt` at the earlier change hashes.
New values are JSON strings stored as bytes. Older Text objects stay
readable and convert on the next title edit. Update all writing devices
before editing offline because older builds still write Text objects.

Notes, highlights and notebook titles use text operations. Tags,
membership, references and many individual fields merge separately.
Concurrent scalar changes
to the same field have one deterministic visible winner. Two different
PDF replacements cannot be combined into a single PDF. A concurrent
move that creates a mind-map cycle is repaired deterministically. Sync
covers the current reading edition and available original, not the
entire database, undo history or every previous edition. Re-download
from the cloud to keep the same identities on new devices. Independently
created notebooks with the same title are distinct.

## Test with disposable data

Run `swift test --filter CloudSyncTests` for the in-memory tests. To include
network tests set `MG_DAV_TEST_PROFILE` to a connection file targeting a
new, empty, disposable WebDAV subfolder. The tests leave sample objects
in that folder and create a disposable child folder for the named-space
round trip. Never use personal credentials or the personal cloud library.
For the simulator-only `StudyTests/testOpenCloudFromMac`,
copy that same profile to the installed app's `Library/Caches/CloudStudyTest.json`
after running the Mac tests. The debug simulator launch arguments
`-isolatedStudyTest -emptyShelf -cloudStudyTest` use the fixture with a
temporary library. Remove the test profile and disposable folder afterwards.
