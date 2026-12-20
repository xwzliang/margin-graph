# MarginGraph and Org-roam

Use one dedicated mirror folder per MarginGraph library. Create `zettel/`
inside your Org-roam directory and choose it in **Notes → Org-roam → Choose
Folder** on Mac. Choosing a folder starts a two-way sync. Once a note has
synced, deleting it on either side also deletes its unchanged counterpart.
Keep a backup and start with an empty folder if you already have a library.

The Mac watches this folder while the library is open. **Sync Now** runs
a full check. **Clear** stops watching and keeps the files. On iPhone and
iPad, use OpenCloud's Zettelkasten Notes sync. When the Mac receives those
changes, it updates the mirror. The local folder and Emacs settings are
Mac-only.

## Emacs setup

Use **Copy Snippet** in the Mac panel to get the exact CLI, database and
directory paths for the active library. Adjust `:load-path` to the folder
containing this README. This example uses `use-package`.

```elisp
(use-package margin-graph-roam
  :ensure nil
  :load-path "~/git/margin-graph/emacs"
  :custom
  (margin-graph-roam-cli-path "/Applications/MarginGraph.app/Contents/MacOS/margingraph-org-sync")
  (margin-graph-roam-database "~/Library/Application Support/MarginGraph/MarginGraph.sqlite")
  (margin-graph-roam-directory "~/org-roam/zettel/")
  :config (margin-graph-roam-mode 1))
```

For Doom Emacs, put this in `config.el` and substitute the paths from Notes.
For Spacemacs, put the same forms in `dotspacemacs/user-config`. These forms
also work in a plain Emacs init file.

```elisp
(add-to-list 'load-path (expand-file-name "~/git/margin-graph/emacs"))
(require 'margin-graph-roam)
(setq margin-graph-roam-directory "~/org-roam/zettel/"
      margin-graph-roam-database "~/Library/Application Support/MarginGraph/MarginGraph.sqlite")
(margin-graph-roam-mode 1)
```

The package searches PATH and MarginGraph.app in /Applications and
~/Applications. For a development build, run `bash scripts/prepare-ui-test-app.sh`
and use the CLI path in Notes. If you switch libraries or clear the folder in
the app, also update the Emacs settings or disable the mode. The CLI runs
independently of the app.

For optional live updates from MarginGraph to Emacs, enable **Notify Emacs
via emacsclient** and start an Emacs server in your init file.

```elisp
(require 'server)
(unless (server-running-p) (server-start))
```

The callback reloads an unmodified visiting buffer and refreshes the
Org-roam index if loaded. Unsaved buffers stay intact. Org-roam is optional.

## Capture and follow links

- Run `M-x margin-graph-roam-capture-fleeting`, type a thought and press
  Return. Emacs publishes a UTF-8 file with a fresh UUID in `fleeting/`
  and imports it asynchronously. The file remains available if the CLI
  fails. Fix the connection and run `M-x margin-graph-roam-sync-all`.
- Run `M-x margin-graph-roam-open-in-app` from anywhere in a note to open
  its file-level UUID in MarginGraph. Open the matching library on the
  Mac first. Subtree IDs and recovery copies cannot redirect this action.
- Run `M-x margin-graph-roam-insert-study-card-link` for a searchable list
  of card labels, notebooks and UUIDs. Choosing a row inserts an Org link
  such as `[[id:UUID][Label]]`. The CLI reads only the configured library,
  and the command works without Org-roam.

## Watch the mirror while MarginGraph is closed

Use the existing database and dedicated mirror shown in **Notes → Org-roam**.
The first pass reconciles both directions, including previously tracked
deletions. Back up both sides before pairing them. The watcher responds to
file events, so use `sync` to export database-only changes made by a separate
process. The Mac app already watches its mirror while running.

```sh
cli=/Applications/MarginGraph.app/Contents/MacOS/margingraph-org-sync
"$cli" watch --db "$HOME/Library/Application Support/MarginGraph/MarginGraph.sqlite" \
    --dir "$HOME/org-roam/zettel" --debounce-ms 350 --json
```

The delay defaults to 350 ms and accepts 1 through 60000 ms. FSEvents
coalesces rapid saves. Missing files, directory changes and dropped events
trigger a full inventory. Ordinary saves reconcile just the changed notes.
The watcher ignores temporary files and recovery copies. Each pass prints
one report, with one JSON object per line when using `--json`. Review
conflicts and validation issues in those reports. Watching continues until
Ctrl-C or SIGTERM, which finishes any pending batch before exit.

For a login agent, replace both example paths with absolute paths. Save the
following as `~/Library/LaunchAgents/local.margingraph.org-watch.plist`.
The agent runs as the signed-in user. It needs read and write access to both
locations. The plist uses literal paths because launchd does not expand
shell variables.

```xml
<?xml version="1.0" encoding="UTF-8"?>
<!DOCTYPE plist PUBLIC "-//Apple//DTD PLIST 1.0//EN" "http://www.apple.com/DTDs/PropertyList-1.0.dtd">
<plist version="1.0">
<dict>
  <key>Label</key><string>local.margingraph.org-watch</string>
  <key>ProgramArguments</key>
  <array>
    <string>/Applications/MarginGraph.app/Contents/MacOS/margingraph-org-sync</string>
    <string>watch</string>
    <string>--db</string><string>/Users/you/Library/Application Support/MarginGraph/MarginGraph.sqlite</string>
    <string>--dir</string><string>/Users/you/org-roam/zettel</string>
    <string>--debounce-ms</string><string>350</string>
  </array>
  <key>RunAtLoad</key><true/>
  <key>ProcessType</key><string>Background</string>
</dict>
</plist>
```

Load or stop the agent from Terminal.

```sh
plist="$HOME/Library/LaunchAgents/local.margingraph.org-watch.plist"
plutil -lint "$plist"
launchctl bootstrap "gui/$(id -u)" "$plist"
# Later, stop the agent before changing library paths.
launchctl bootout "gui/$(id -u)" "$plist"
```

## Workflow

- Save a UTF-8 Org file with a file-level `:ID:` UUID and `#+nodeType:` of
  `fleeting`, `permanent`, `literature` or `project`. Keep its UUID when moving it.
  Set `#+nodeSubType:` to the project name for project notes.
- Write Permanent and Literature abstracts as a single sentence. A final
  stop is optional. A second sentence after 。, ！, ？, !, ? or a period
  followed by whitespace fails validation. Decimals, versions and common
  abbreviations such as e.g. and i.e. are allowed. Use 6–140 trimmed
  characters for CJK, or at least five words and at most 250 characters
  otherwise. Projects need a title or body. Fleeting notes need no title.
  Invalid saves remain on disk. Correct the file and save again.
- `M-x margin-graph-roam-convert-fleeting-to-permanent` prompts for a
  valid abstract, keeps your other tags, moves the current file and syncs
  the mirror. Ordinary tags such as `#wiki` and `project/reading` stay
  readable. The mirror prefixes tags containing colons or whitespace
  with `MG%` and percent-encodes the tag. It also escapes literal tags
  starting with that prefix. Keep these tokens intact in Emacs.
- Use `[[id:UUID][description]]` for both Study and Zettel links. Org
  inserts a zero-width space between adjacent closing brackets within a
  description, including a bracket at the end. MarginGraph removes that
  separator when displaying link labels.
- `M-x margin-graph-roam-open-in-app` opens the note on Mac.
- `M-x margin-graph-roam-sync-all` checks both sides and refreshes
  Org-roam. Set `margin-graph-roam-auto-sync` to nil to disable the
  after-save CLI call. Disabling `margin-graph-roam-strict-title-validation`
  skips only the Emacs preflight. The Swift importer still validates.
- Keep Reference's one-file-per-key literature folder separate. Only those
  bibliography nodes own `:ROAM_REFS:`. Atomic literature notes share
  `:CITATION_KEY:`, `#+nodeSubType:` and a `:literature:` file tag.
  The mirror preserves custom drawers and aliases. Legacy references
  become inert `:MG_ROAM_REFS:` properties on export.

### Resolving conflicts

Open **Conflicts** in the Mac mirror status or settings to compare the
database version (**Mine**) with the Org file (**Other**) line by line.
Choose **Keep Mine**, **Keep Other** or **Merge Manually**. Keep the
original Org ID in a manual merge. If either side changes during review,
run **Re-sync** and compare again. The recovery copy remains on disk.

**Reveal in Finder** shows the database version in a timestamped
`.conflict-*.org` copy. The original file holds the external edits.
The copy uses `:MG_CONFLICT_ID:` to avoid duplicating Org-roam IDs.
Back up both files before merging. To establish the database version as
the baseline, replace the original's contents with the copy, removing
its first annotation line and changing `:MG_CONFLICT_ID:` back to `:ID:`
throughout. Preserve the final newline. Run **Re-sync**, then apply the
desired external edits to the original and save. Remove the recovery
copy after checking both sides. If a deletion races an edit, the edited
side is restored and counted as recovered.

## Choose a sync workflow

| Task | Command or control |
| --- | --- |
| Bring an existing vault into Notes once | **Import Vault…** or `import-vault` |
| Edit the same notes in both apps | Pair a separate mirror and use `margin-graph-roam-sync-all` |
| Process saves with the Mac app closed | Run `watch` on that mirror |
| Send the resulting notes to another device | Sync **Zettelkasten Notes** in OpenCloud |

Before switching local libraries, stop the watcher and update both paths
in Emacs. A deep link opens an ID in the active library. It does not
select a database. After installing an updated app, restart a running
watcher to load the bundled CLI. If a capture seems missing, check its
file in `fleeting/` and the last sync report before capturing it again.

Keep equations and fenced code as source in Org. The formatted preview
in MarginGraph is local to the reader. Use **Export Notes…** to create
a separate Markdown collection or an offline HTML site outside the mirror.

## CLI and verification

Run these commands from the repository root.

```sh
swift build --product margingraph-org-sync
cli=.build/debug/margingraph-org-sync
dir="$HOME/org-roam/zettel"
db="$HOME/Library/Application Support/MarginGraph/MarginGraph.sqlite"
"$cli" sync --db "$db" --dir "$dir" --json
"$cli" study-cards --db "$db" --json
"$cli" validate "$file" --json
"$cli" import-file --db "$db" --dir "$dir" "$file"
"$cli" export-note --db "$db" --dir "$dir" "$uuid"
emacs -Q --batch -f batch-byte-compile emacs/margin-graph-roam.el
emacs -Q --batch -L emacs -l margin-graph-roam-tests -f ert-run-tests-batch-and-exit
```

Set `file` to an Org path and `uuid` to a note ID. The default database is
the built-in library shown above. All commands accept `--json`. Exit codes
are 0 for success or no change, 1 for usage or runtime errors, 2 for
validation failures and 3 for conflicts. Run a full sync after moving or
deleting files while neither the app nor the watcher is running.
