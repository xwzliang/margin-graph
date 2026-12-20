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

## CLI and verification

Run these commands from the repository root.

```sh
swift build --product margingraph-org-sync
cli=.build/debug/margingraph-org-sync
dir="$HOME/org-roam/zettel"
db="$HOME/Library/Application Support/MarginGraph/MarginGraph.sqlite"
"$cli" sync --db "$db" --dir "$dir" --json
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
deleting files while the app is closed.
