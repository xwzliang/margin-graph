;;; margin-graph-roam.el --- Mirror MarginGraph Zettel notes -*- lexical-binding: t; -*-

;; Package-Requires: ((emacs "27.1"))
;; Version: 0.2

;;; Commentary:
;; Configure the dedicated zettel directory, then enable margin-graph-roam-mode.
;; The Swift CLI owns all SQLite and three-way reconciliation work.

;;; Code:
(require 'subr-x)
(require 'seq)
(require 'json)
(declare-function org-id-uuid "org-id" ())
(declare-function org-link-make-string "ol" (link &optional description))
(require 'ucs-normalize)
(declare-function org-roam-db-update-file "org-roam-db" (&optional file-path no-require))
(declare-function org-roam-db-sync "org-roam-db" (&optional force))

(defgroup margin-graph-roam nil
  "Work with MarginGraph notes in Org files."
  :group 'applications)

(defcustom margin-graph-roam-directory "~/org-roam/zettel/"
  "Dedicated mirror directory, separate from bibliography nodes."
  :type 'directory)

(defcustom margin-graph-roam-database
  "~/Library/Application Support/MarginGraph/MarginGraph.sqlite"
  "SQLite database belonging to this mirror."
  :type 'file)

(defcustom margin-graph-roam-cli-path
  (or (executable-find "margingraph-org-sync")
      (let ((name "MarginGraph.app/Contents/MacOS/margingraph-org-sync"))
        (seq-find #'file-executable-p
                  (mapcar (lambda (dir) (expand-file-name name dir))
                          '("/Applications" "~/Applications"))))
      "margingraph-org-sync")
  "Executable path from the Org-roam settings in Notes."
  :type 'string)

(defcustom margin-graph-roam-strict-title-validation t
  "When non-nil, check abstracts before invoking the strict Swift importer."
  :type 'boolean)

(defcustom margin-graph-roam-auto-sync t
  "When non-nil, import saved mirror files while the global mode is active."
  :type 'boolean)

(defconst margin-graph-roam--space
  "[ \t\r\n\f\v\u0085\u00a0\u1680\u2000-\u200a\u2028\u2029\u202f\u205f\u3000]+")

(defun margin-graph-roam--trim (text)
  (string-trim text margin-graph-roam--space margin-graph-roam--space))

(defun margin-graph-roam--multiple-sentences-p (title)
  "Match sentence boundaries using the same exceptions as the Swift validator."
  (let* ((case-fold-search t)
         (text (replace-regexp-in-string
                "\\b\\(?:e\\.g\\|i\\.e\\|mr\\|mrs\\|ms\\|dr\\|prof\\|vs\\|etc\\)\\."
                "abbr" title))
         (space (substring margin-graph-roam--space 1 -2))
         (close (concat "]\"'”’」』】）)" space)))
    (string-match-p
     (concat "\\(?:[。！？!?]\\|\\.[" close "]\\)[" close "。！？!?.]*[^" close "。！？!?.]")
     text)))

(defun margin-graph-roam-validate-title (title)
  "Return non-nil if TITLE is a valid atomic abstract."
  (let* ((text (margin-graph-roam--trim title))
         (count (length (ucs-normalize-NFC-string text))))
    (and (<= count 250)
         (not (margin-graph-roam--multiple-sentences-p text))
         (if (string-match-p "[\u3040-\u30ff\u3400-\u4dbf\u4e00-\u9fff\uf900-\ufaff\uff66-\uff9f]" text)
             (<= 6 count 140)
           (>= (length (split-string text margin-graph-roam--space t)) 5)))))

(defun margin-graph-roam--mirror-p (file)
  (and file margin-graph-roam-directory (not (file-remote-p file))
       (not (file-symlink-p file))
       (let ((name (downcase (file-name-nondirectory file))))
         (and (string-suffix-p ".org" name)
              (not (string-prefix-p "." name))
              (not (string-prefix-p "#" name))
              (not (string-match-p (regexp-quote ".conflict-") name))))
       (file-in-directory-p file (expand-file-name margin-graph-roam-directory))))

(defun margin-graph-roam--header-end ()
  "Return the start of the body after keywords and file drawers."
  (save-excursion
    (goto-char (point-min))
    (let ((case-fold-search t))
      (while (cond ((looking-at "[ \t]*\\(?:#\\+.*\\|# .*\\|$\\)") (zerop (forward-line)))
                   ((looking-at "[ \t]*:[[:alnum:]_@-]+:[ \t]*$")
                    (and (re-search-forward "^[ \t]*:END:[ \t]*$" nil t)
                         (zerop (forward-line)))))))
    (point)))

(defun margin-graph-roam--keyword (name &optional replacement)
  (save-excursion
    (let ((end (margin-graph-roam--header-end)) (case-fold-search t))
      (goto-char (point-min))
      (if (re-search-forward (concat "^[ \t]*#\\+" name ":[ \t]*\\(.*\\)$") end t)
          (if replacement (replace-match replacement t t nil 1)
            (margin-graph-roam--trim (match-string-no-properties 1)))
        (when replacement
          (goto-char end)
          (skip-chars-backward " \t\n")
          (insert "\n#+" name ": " replacement))))))

(defun margin-graph-roam--kind ()
  (downcase (or (margin-graph-roam--keyword "nodeType")
                (car (split-string (file-relative-name buffer-file-name
                                                        margin-graph-roam-directory) "/"))
                "permanent")))

(defun margin-graph-roam--validation-error ()
  (let ((title (or (margin-graph-roam--keyword "title") "")))
    (pcase (margin-graph-roam--kind)
      ("fleeting" nil)
      ("project"
       (when (and (string-empty-p title)
                  (string-empty-p (margin-graph-roam--trim
                                   (buffer-substring-no-properties
                                    (margin-graph-roam--header-end) (point-max)))))
         "Enter a project title or some content."))
      (_ (unless (margin-graph-roam-validate-title title)
           "Use one sentence with 6–140 CJK characters or at least 5 words in at most 250 characters.")))))

(defun margin-graph-roam--run (command &optional file)
  (let ((buffer (generate-new-buffer " *MarginGraph sync*"))
        (args (list margin-graph-roam-cli-path command
                    "--db" (expand-file-name margin-graph-roam-database)
                    "--dir" (expand-file-name margin-graph-roam-directory))))
    (condition-case err
        (make-process
         :name "MarginGraph sync" :noquery t :buffer buffer :connection-type 'pipe
         :command (if file (append args (list (expand-file-name file))) args)
         :sentinel
         (lambda (process _event)
           (when (memq (process-status process) '(exit signal))
             (unwind-protect
                 (let ((out (with-current-buffer buffer (string-trim (buffer-string)))))
                   (pcase (process-exit-status process)
                     (0 (message "MarginGraph: %s" out))
                     (2 (message "MarginGraph validation: %s" out))
                     (3 (message "MarginGraph conflict: %s" out))
                     (_ (message "MarginGraph sync failed: %s" out)))
                   (when (and (not file) (featurep 'org-roam) (fboundp 'org-roam-db-sync))
                     (org-roam-db-sync)))
               (kill-buffer buffer)))))
      (error (kill-buffer buffer)
             (message "MarginGraph: %s" (error-message-string err))))))

(defun margin-graph-roam--after-save ()
  (when (and margin-graph-roam-auto-sync (margin-graph-roam--mirror-p buffer-file-name))
    (save-restriction
      (widen)
      (let ((warning (and margin-graph-roam-strict-title-validation
                          (margin-graph-roam--validation-error))))
        (if warning (message "MarginGraph: saved locally, sync skipped. %s" warning)
          (margin-graph-roam--run "import-file" buffer-file-name))))))

;;;###autoload
(define-minor-mode margin-graph-roam-mode
  "Import saved Zettel files asynchronously."
  :global t :group 'margin-graph-roam
  (if margin-graph-roam-mode
      (add-hook 'after-save-hook #'margin-graph-roam--after-save)
    (remove-hook 'after-save-hook #'margin-graph-roam--after-save)))

(defun margin-graph-roam-on-external-change (file)
  "Refresh an unmodified buffer visiting FILE and update Org-roam."
  (when (and (margin-graph-roam--mirror-p file) (file-readable-p file))
    (when-let ((buf (find-buffer-visiting file)))
      (with-current-buffer buf
        (unless (buffer-modified-p) (revert-buffer t t t))))
    (when (and (featurep 'org-roam) (fboundp 'org-roam-db-update-file))
      (org-roam-db-update-file file))))

;;;###autoload
(defun margin-graph-roam-sync-all ()
  "Reconcile the mirror, then refresh Org-roam if loaded."
  (interactive)
  (margin-graph-roam--run "sync"))

(defun margin-graph-roam--uuid-p (id)
  (and id (string-match-p
           "\\`[[:xdigit:]]\\{8\\}\\(?:-[[:xdigit:]]\\{4\\}\\)\\{3\\}-[[:xdigit:]]\\{12\\}\\'" id)))

;;;###autoload
(defun margin-graph-roam-capture-fleeting (text)
  "Capture TEXT as a new fleeting note and import it asynchronously."
  (interactive (list (read-string "Fleeting thought: ")))
  (require 'org-id)
  (when (string-empty-p (margin-graph-roam--trim text))
    (user-error "Enter a thought to capture"))
  (let* ((root (directory-file-name (expand-file-name margin-graph-roam-directory)))
         (dir (expand-file-name "fleeting" root))
         (id (org-id-uuid))
         (file (expand-file-name (concat id ".org") dir))
         (coding-system-for-write 'utf-8-unix))
    (when (or (file-remote-p root) (file-symlink-p root) (file-symlink-p dir)
              (not (file-directory-p root)))
      (user-error "Choose an existing local MarginGraph mirror"))
    (unless (file-directory-p dir) (make-directory dir t))
    ;; Publish a complete file. Retain the capture if import fails.
    (let ((tmp (make-temp-file (expand-file-name ".capture-" dir))))
      (unwind-protect
          (progn
            (with-temp-file tmp
              (insert ":PROPERTIES:\n:ID: " id "\n:END:\n#+nodeType: fleeting\n\n")
              ;; Separate keyword-like prose from the file header.
              (when (string-match-p "\\`[ \t]*\\(?:#\\+\\|:.*:\\)" text) (insert "\n"))
              (insert text "\n"))
            (rename-file tmp file))
        (when (file-exists-p tmp) (delete-file tmp))))
    (margin-graph-roam--run "import-file" file)
    file))

;;;###autoload
(defun margin-graph-roam-open-in-app ()
  "Open the current file's unique file-level note in MarginGraph."
  (interactive)
  (save-restriction
    (widen)
    (save-excursion
      (goto-char (point-min))
      (let ((case-fold-search t) (end (margin-graph-roam--header-end)) id)
        (while (re-search-forward "^[ \t]*:PROPERTIES:[ \t]*$" end t)
          (let ((stop (save-excursion (re-search-forward "^[ \t]*:END:[ \t]*$" end t))))
            (unless stop (user-error "Unterminated file properties"))
            (while (re-search-forward "^[ \t]*:ID:[ \t]*\\(.*\\)$" stop t)
              (when id (user-error "Repeated file-level Org UUID"))
              (setq id (string-trim (match-string-no-properties 1))))
            (goto-char stop)))
        (unless (margin-graph-roam--uuid-p id)
          (user-error "Missing or invalid file-level Org UUID"))
        (start-process "MarginGraph open" nil "open" (concat "margin-graph://zettel/" id))))))

(defun margin-graph-roam--study-cards ()
  "Read Study labels with one read-only CLI call."
  (let ((db (expand-file-name margin-graph-roam-database))
        (coding-system-for-read 'utf-8-unix))
    (when (file-remote-p db) (user-error "Choose a local library path"))
    (with-temp-buffer
      (unless (equal 0 (process-file margin-graph-roam-cli-path nil t nil
                                     "study-cards" "--db" db "--json"))
        (user-error "Could not list Study cards: %s" (string-trim (buffer-string))))
      (goto-char (point-min))
      (json-parse-buffer :array-type 'list :object-type 'alist))))

;;;###autoload
(defun margin-graph-roam-insert-study-card-link ()
  "Choose a Study card by notebook, label or UUID and insert its Org link."
  (interactive)
  (require 'org)
  (let ((choices
         (mapcar (lambda (card)
                   (cons (format "%s · %s · %s" (alist-get 'label card)
                                 (alist-get 'notebook card) (alist-get 'id card)) card))
                 (margin-graph-roam--study-cards))))
    (unless choices (user-error "No Study cards in this library"))
    (let* ((name (completing-read "Study card: " choices nil t))
           (card (cdr (assoc name choices)))
           (id (alist-get 'id card)))
      (unless (margin-graph-roam--uuid-p id)
        (user-error "No valid Study card selected"))
      (insert (org-link-make-string (concat "id:" id) (alist-get 'label card))))))

;;;###autoload
(defun margin-graph-roam-convert-fleeting-to-permanent ()
  "Promote this fleeting file and sync it without changing its UUID."
  (interactive)
  (save-restriction
    (widen)
    (unless (and (margin-graph-roam--mirror-p buffer-file-name)
                 (equal (margin-graph-roam--kind) "fleeting"))
      (user-error "Visit a fleeting note in the configured mirror"))
    (let* ((dir (expand-file-name "permanent/" margin-graph-roam-directory))
           (target (expand-file-name (file-name-nondirectory buffer-file-name) dir))
           (title (read-string "Atomic abstract: "))
           (margin-graph-roam-auto-sync nil))
      (while (not (margin-graph-roam-validate-title title))
        (setq title (read-string "Use one sentence with 6–140 CJK chars or 5+ words, ≤250 chars: " title)))
      (when (or (file-symlink-p (directory-file-name dir)) (file-exists-p target)
                (file-symlink-p target))
        (user-error "Unsafe or occupied destination: %s" target))
      (make-directory dir t)
      (unless (verify-visited-file-modtime (current-buffer))
        (user-error "The file changed on disk.  Review changes before promoting"))
      (atomic-change-group
        (margin-graph-roam--keyword "title"
                                    (replace-regexp-in-string "[\r\n]+" " " (margin-graph-roam--trim title)))
        (margin-graph-roam--keyword "nodeType" "permanent")
        (let* ((value (or (margin-graph-roam--keyword "filetags") ""))
               (tags (split-string value (if (string-prefix-p ":" value) ":" "[: \t]+") t))
               (kept (seq-remove (lambda (tag) (member (downcase tag) '("fleeting" "permanent"))) tags)))
          (margin-graph-roam--keyword "filetags"
                                      (concat ":permanent:" (mapconcat (lambda (tag) (concat tag ":")) kept "")))))
      (rename-file buffer-file-name target)
      (set-visited-file-name target t t)
      (save-buffer)
      (margin-graph-roam-sync-all))))

(provide 'margin-graph-roam)
;;; margin-graph-roam.el ends here
