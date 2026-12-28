;;; check-ecosystem-boundaries.el --- Ecosystem-wide cross-repo boundary lint -*- lexical-binding: t; -*-

;; Copyright (C) 2026  Ryan.K
;; SPDX-License-Identifier: AGPL-3.0-or-later

;;; Commentary:

;; Standalone cross-repository static architecture linter for the LispM
;; ecosystem.  Scans sibling `lispm' and `lispm-*' repositories under a
;; workspace root and reports:
;;   1. Cross-repo private (`--') symbol leaks (`*--*' owned by another repo).
;;   2. Duplicate `(provide '...)' feature shadowing across repositories.
;;   3. Legacy `(lispm-sdk ...)' entries in `Package-Requires' headers.
;;
;; Supports `--strict' (fail on any finding; default when no baseline is
;; supplied), `--baseline FILE' (fail only on findings absent from FILE),
;; and `--write-baseline FILE' (snapshot current finding keys to FILE).

;;; Code:

(require 'cl-lib)
(require 'seq)
(require 'subr-x)

(defconst lispm-eco-lint--default-root
  (file-name-directory
   (directory-file-name
    (file-name-directory
     (directory-file-name
      (file-name-directory (or load-file-name buffer-file-name default-directory))))))
  "Default workspace root (parent directory of the `lispm' umbrella repo).")

(defconst lispm-eco-lint--ignored-dirs
  '(".git" ".cache" ".claude" ".github" ".worktrees"
    "build" "dist" "elpa" "eln-cache" "node_modules" "vendor"
    "test" "tests" "bench")
  "Directory basenames skipped when scanning for Elisp sources.")

(defconst lispm-eco-lint--defining-heads
  '(defun defmacro defsubst defvar defvar-local defvar-keymap defconst
    defcustom defface defalias defvaralias define-minor-mode
    define-derived-mode define-error cl-defun cl-defmacro
    cl-defmethod cl-defgeneric)
  "Top-level Elisp defining forms that introduce named symbols.")

(defun lispm-eco-lint--private-symbol-p (sym)
  "Return non-nil when SYM is a private (`--') symbol."
  (and (symbolp sym)
       (string-match-p "--" (symbol-name sym))))

(defun lispm-eco-lint--ignored-file-p (rel-path)
  "Return non-nil when REL-PATH is a test, benchmark, or lockfile."
  (let ((parts (split-string rel-path "/" t))
        (base (file-name-nondirectory rel-path)))
    (or (seq-some (lambda (dir) (member dir lispm-eco-lint--ignored-dirs))
                  (butlast parts))
        (string-prefix-p ".#" base)
        (string-suffix-p "-test.el" base)
        (string-suffix-p "-tests.el" base))))

(defun lispm-eco-lint--dir-has-elisp-p (dir)
  "Return non-nil when DIR or DIR/lisp directly contains an `.el' file."
  (seq-some (lambda (candidate)
              (and (file-directory-p candidate)
                   (directory-files candidate nil "\\`[^.].*\\.el\\'" t)))
            (list dir (expand-file-name "lisp" dir))))

(defun lispm-eco-lint--repo-dir-p (dir)
  "Return non-nil when DIR is a top-level `lispm' or `lispm-*' repository.
Git worktrees (where `.git' is a regular file) and non-repo grouping
directories without Elisp sources are excluded."
  (let ((name (file-name-nondirectory (directory-file-name dir)))
        (dot-git (expand-file-name ".git" dir)))
    (and (not (file-symlink-p dir))
         (file-directory-p dir)
         (string-match-p "\\`lispm\\(?:-.+\\)?\\'" name)
         (if (file-exists-p dot-git)
             (file-directory-p dot-git)
           (lispm-eco-lint--dir-has-elisp-p dir)))))

(defun lispm-eco-lint-discover-repos (root)
  "Return sorted alist of `(REPO-NAME . ABS-DIR)' under ROOT."
  (let (repos)
    (when (file-directory-p root)
      (dolist (entry (directory-files root t "\\`[^.]"))
        (when (lispm-eco-lint--repo-dir-p entry)
          (push (cons (file-name-nondirectory (directory-file-name entry))
                      (directory-file-name entry))
                repos))))
    (sort repos (lambda (a b) (string< (car a) (car b))))))

(defun lispm-eco-lint--walk-elisp-files (root dir)
  "Recursively collect `(REL-PATH . ABS-PATH)' `.el' files under DIR in ROOT."
  (let (files)
    (dolist (entry (directory-files dir t "\\`[^.]"))
      (let ((name (file-name-nondirectory entry)))
        (cond
         ((file-symlink-p entry) nil)
         ((file-directory-p entry)
          (unless (member name lispm-eco-lint--ignored-dirs)
            (setq files (nconc (lispm-eco-lint--walk-elisp-files root entry) files))))
         ((and (file-regular-p entry)
               (string-suffix-p ".el" name))
          (let ((rel (file-relative-name entry root)))
            (unless (lispm-eco-lint--ignored-file-p rel)
              (push (cons rel entry) files)))))))
    files))

(defun lispm-eco-lint--git-elisp-files (repo-dir)
  "Return list of `(REL-PATH . ABS-PATH)' for tracked `.el' files in REPO-DIR."
  (with-temp-buffer
    (when (zerop (call-process "git" nil t nil "-C" repo-dir
                               "ls-files" "-z" "--" "*.el"))
      (let (files)
        (dolist (rel (split-string (buffer-string) "\0" t))
          (let ((abs (expand-file-name rel repo-dir)))
            (when (and (not (lispm-eco-lint--ignored-file-p rel))
                       (file-regular-p abs))
              (push (cons rel abs) files))))
        files))))

(defun lispm-eco-lint--repo-elisp-files (repo-dir)
  "Return sorted `(REL-PATH . ABS-PATH)' non-test `.el' files in REPO-DIR."
  (let ((files (if (and (file-directory-p (expand-file-name ".git" repo-dir))
                        (executable-find "git"))
                   (lispm-eco-lint--git-elisp-files repo-dir)
                 (lispm-eco-lint--walk-elisp-files repo-dir repo-dir))))
    (sort files (lambda (a b) (string< (car a) (car b))))))

(defun lispm-eco-lint--struct-opt-symbols (opts key default-sym)
  "Return generated symbol list for `cl-defstruct' option KEY in OPTS.
Falls back to DEFAULT-SYM when KEY is absent or given with no argument."
  (let ((matches (seq-filter (lambda (opt)
                               (or (eq opt key)
                                   (and (consp opt) (eq (car opt) key))))
                             opts)))
    (if (null matches)
        (list default-sym)
      (delq nil
            (mapcar (lambda (opt)
                      (cond
                       ((eq opt key) default-sym)
                       ((null (cdr opt)) default-sym)
                       ((symbolp (cadr opt)) (cadr opt))))
                    matches)))))

(defun lispm-eco-lint--record-struct-defs (form repo defs)
  "Record private `--' symbols defined by `cl-defstruct' FORM in REPO into DEFS."
  (let* ((spec (cadr form))
         (name (if (consp spec) (car spec) spec))
         (opts (and (consp spec) (cdr spec)))
         (conc-opt (seq-find (lambda (opt)
                               (or (eq opt :conc-name)
                                   (and (consp opt) (eq (car opt) :conc-name))))
                             opts))
         (conc (cond
                ((or (null conc-opt) (eq conc-opt :conc-name)
                     (and (consp conc-opt) (null (cdr conc-opt))))
                 (concat (symbol-name name) "-"))
                ((cadr conc-opt) (format "%s" (cadr conc-opt)))
                (t "")))
         (generated
          (append
           (list name)
           (lispm-eco-lint--struct-opt-symbols
            opts :constructor (intern (format "make-%s" name)))
           (lispm-eco-lint--struct-opt-symbols
            opts :predicate (intern (format "%s-p" name)))
           (lispm-eco-lint--struct-opt-symbols
            opts :copier (intern (format "copy-%s" name))))))
    (dolist (sym generated)
      (when (lispm-eco-lint--private-symbol-p sym)
        (cl-pushnew repo (gethash sym defs) :test #'equal)))
    (dolist (slot (cddr form))
      (unless (stringp slot)
        (let* ((sname (if (consp slot) (car slot) slot))
               (acc (intern (format "%s%s" conc sname))))
          (when (lispm-eco-lint--private-symbol-p acc)
            (cl-pushnew repo (gethash acc defs) :test #'equal)))))))

(defun lispm-eco-lint--record-private-defs (form repo defs)
  "Record private `--' symbol definitions in FORM from REPO into DEFS."
  (when (consp form)
    (let ((head (car form)))
      (cond
       ((and (eq head 'defvar) (= (length form) 2)) nil)
       ((memq head lispm-eco-lint--defining-heads)
        (let ((sym (cadr form)))
          (when (and (consp sym) (eq (car sym) 'quote))
            (setq sym (cadr sym)))
          (when (lispm-eco-lint--private-symbol-p sym)
            (cl-pushnew repo (gethash sym defs) :test #'equal))))
       ((eq head 'cl-defstruct)
        (lispm-eco-lint--record-struct-defs form repo defs))
       ((memq head '(eval-when-compile eval-and-compile progn))
        (dolist (sub (cdr form))
          (lispm-eco-lint--record-private-defs sub repo defs)))
       ((memq head '(when unless with-eval-after-load))
        (dolist (sub (cddr form))
          (lispm-eco-lint--record-private-defs sub repo defs)))))))

(defun lispm-eco-lint--record-provides (form repo rel-path provides)
  "Record `(provide ...)' in FORM from REPO/REL-PATH into PROVIDES."
  (when (consp form)
    (let ((head (car form)))
      (cond
       ((and (eq head 'provide)
             (consp (cdr form))
             (consp (cadr form))
             (eq (car (cadr form)) 'quote)
             (symbolp (cadr (cadr form))))
        (let ((feature (symbol-name (cadr (cadr form)))))
          (cl-pushnew (cons repo rel-path) (gethash feature provides) :test #'equal)))
       ((memq head '(eval-when-compile eval-and-compile progn))
        (dolist (sub (cdr form))
          (lispm-eco-lint--record-provides sub repo rel-path provides)))
       ((memq head '(when unless))
        (dolist (sub (cddr form))
          (lispm-eco-lint--record-provides sub repo rel-path provides)))))))

(defun lispm-eco-lint--extract-package-requires ()
  "Extract parsed `Package-Requires' list from the current buffer header, or nil."
  (save-excursion
    (goto-char (point-min))
    (let ((limit (or (save-excursion
                       (when (re-search-forward "^;;; Code:" nil t)
                         (match-beginning 0)))
                     (save-excursion
                       (forward-line 80)
                       (point)))))
      (when (re-search-forward "^;;[ \t]*Package-Requires:[ \t]*\\(.*\\)$" limit t)
        (let ((parts (list (match-string-no-properties 1))))
          (forward-line 1)
          (while (and (< (point) limit)
                      (looking-at "^;;[ \t]+\\([^ \t\n].*\\)$")
                      (not (looking-at "^;;[ \t]*[A-Za-z0-9-]+:")))
            (push (match-string-no-properties 1) parts)
            (forward-line 1))
          (condition-case nil
              (car (read-from-string (string-join (nreverse parts) " ")))
            (error nil)))))))

(defun lispm-eco-lint--read-file (repo rel-path abs-path)
  "Read ABS-PATH for REPO/REL-PATH and return `(FORMS . LEGACY-FINDING)'."
  (with-temp-buffer
    (insert-file-contents abs-path)
    (let* ((reqs (lispm-eco-lint--extract-package-requires))
           (sdk-entry (and (listp reqs) (assq 'lispm-sdk reqs)))
           (legacy (when sdk-entry
                     (list :kind 'legacy-package-requires
                           :repo repo
                           :file rel-path
                           :spec (format "%S" sdk-entry))))
           forms)
      (goto-char (point-min))
      (condition-case nil
          (while (progn (skip-chars-forward " \t\n\r") (not (eobp)))
            (push (read (current-buffer)) forms))
        ((end-of-file invalid-read-syntax) nil))
      (cons (nreverse forms) legacy))))

(defun lispm-eco-lint--collect-private-refs (forms repo rel-path defs)
  "Return private-leak findings for FORMS in REPO/REL-PATH against DEFS."
  (let ((seen (make-hash-table :test #'eq))
        leaks)
    (cl-labels
        ((walk (form)
           (cond
            ((symbolp form)
             (when (and (lispm-eco-lint--private-symbol-p form)
                        (not (gethash form seen)))
               (when-let* ((owners (gethash form defs)))
                 (unless (member repo owners)
                   (puthash form t seen)
                   (push (list :kind 'private-leak
                               :repo repo
                               :file rel-path
                               :symbol (symbol-name form)
                               :owners (sort (copy-sequence owners) #'string<))
                         leaks)))))
            ((consp form)
             (let ((tail form))
               (while (consp tail)
                 (walk (car tail))
                 (setq tail (cdr tail)))
               (when tail (walk tail))))
            ((vectorp form)
             (dotimes (i (length form))
               (walk (aref form i)))))))
      (dolist (form forms)
        (walk form)))
    leaks))

(defun lispm-eco-lint--duplicate-provide-findings (provides)
  "Return duplicate-provide findings from PROVIDES hash table."
  (let (findings)
    (maphash
     (lambda (feature locations)
       (let ((repos (sort (delete-dups (mapcar #'car locations)) #'string<)))
         (when (> (length repos) 1)
           (push (list :kind 'duplicate-provide
                       :feature feature
                       :repos repos
                       :providers (sort (mapcar (lambda (loc)
                                                  (format "%s:%s" (car loc) (cdr loc)))
                                                locations)
                                        #'string<))
                 findings))))
     provides)
    findings))

(defun lispm-eco-lint-finding-key (finding)
  "Return canonical deterministic string key for FINDING."
  (pcase (plist-get finding :kind)
    ('private-leak
     (format "private-leak|%s|%s|%s"
             (plist-get finding :repo)
             (plist-get finding :file)
             (plist-get finding :symbol)))
    ('duplicate-provide
     (format "duplicate-provide|%s|%s"
             (plist-get finding :feature)
             (string-join (plist-get finding :repos) ",")))
    ('legacy-package-requires
     (format "legacy-package-requires|%s|%s"
             (plist-get finding :repo)
             (plist-get finding :file)))
    (other (error "Unknown finding kind: %S" other))))

(defun lispm-eco-lint-format-finding (finding)
  "Format FINDING as a single human-readable diagnostic line."
  (pcase (plist-get finding :kind)
    ('private-leak
     (format "[private-leak] %s:%s references `%s' (owned by %s)"
             (plist-get finding :repo)
             (plist-get finding :file)
             (plist-get finding :symbol)
             (string-join (plist-get finding :owners) ", ")))
    ('duplicate-provide
     (format "[duplicate-provide] `%s' provided in multiple repos: %s"
             (plist-get finding :feature)
             (string-join (plist-get finding :providers) ", ")))
    ('legacy-package-requires
     (format "[legacy-package-requires] %s:%s declares %s"
             (plist-get finding :repo)
             (plist-get finding :file)
             (plist-get finding :spec)))
    (other (format "[%s] %S" other finding))))

(defun lispm-eco-lint--count-by-kind (findings)
  "Return plist of counts for FINDINGS keyed by finding kind."
  (let ((leaks 0) (dups 0) (legacy 0))
    (dolist (f findings)
      (pcase (plist-get f :kind)
        ('private-leak (cl-incf leaks))
        ('duplicate-provide (cl-incf dups))
        ('legacy-package-requires (cl-incf legacy))))
    (list :private-leak leaks
          :duplicate-provide dups
          :legacy-package-requires legacy)))

(defun lispm-eco-lint-scan (root)
  "Scan all sibling `lispm*' repositories under ROOT.
Return plist `(:root DIR :repos LIST :files INT :findings LIST :counts PLIST)'."
  (unless (file-directory-p root)
    (error "Workspace root directory does not exist: %s" root))
  (let* ((repos (lispm-eco-lint-discover-repos root))
         (defs (make-hash-table :test #'eq))
         (provides (make-hash-table :test #'equal))
         (parsed-files nil)
         (findings nil)
         (file-count 0))
    ;; Pass 1: parse files, record private definitions, provides, and legacy headers.
    (pcase-dolist (`(,repo . ,repo-dir) repos)
      (pcase-dolist (`(,rel . ,abs) (lispm-eco-lint--repo-elisp-files repo-dir))
        (cl-incf file-count)
        (pcase-let* ((`(,forms . ,legacy)
                      (lispm-eco-lint--read-file repo rel abs)))
          (when legacy
            (push legacy findings))
          (dolist (form forms)
            (lispm-eco-lint--record-private-defs form repo defs)
            (lispm-eco-lint--record-provides form repo rel provides))
          (push (list repo rel forms) parsed-files))))
    ;; Pass 2: collect cross-repo private symbol references and duplicate provides.
    (pcase-dolist (`(,repo ,rel ,forms) parsed-files)
      (setq findings
            (nconc (lispm-eco-lint--collect-private-refs forms repo rel defs)
                   findings)))
    (setq findings
          (nconc (lispm-eco-lint--duplicate-provide-findings provides)
                 findings))
    (setq findings
          (sort findings (lambda (a b)
                           (string< (lispm-eco-lint-finding-key a)
                                    (lispm-eco-lint-finding-key b)))))
    (list :root (expand-file-name root)
          :repos (mapcar #'car repos)
          :files file-count
          :findings findings
          :counts (lispm-eco-lint--count-by-kind findings))))

(defun lispm-eco-lint-apply-baseline (findings baseline-keys)
  "Partition FINDINGS against BASELINE-KEYS list.
Return plist `(:new LIST :known LIST :stale-keys LIST)'."
  (let ((baseline-set (make-hash-table :test #'equal))
        (seen-keys (make-hash-table :test #'equal))
        new-findings known-findings stale-keys)
    (dolist (key baseline-keys)
      (puthash key t baseline-set))
    (dolist (f findings)
      (let ((key (lispm-eco-lint-finding-key f)))
        (puthash key t seen-keys)
        (if (gethash key baseline-set)
            (push f known-findings)
          (push f new-findings))))
    (dolist (key baseline-keys)
      (unless (gethash key seen-keys)
        (push key stale-keys)))
    (list :new (nreverse new-findings)
          :known (nreverse known-findings)
          :stale-keys (sort (delete-dups stale-keys) #'string<))))

(defun lispm-eco-lint-read-baseline (file)
  "Read baseline finding keys from lisp-data FILE."
  (with-temp-buffer
    (insert-file-contents file)
    (goto-char (point-min))
    (let ((data (read (current-buffer))))
      (unless (and (listp data) (seq-every-p #'stringp data))
        (error "Invalid baseline format in %s: expected list of strings" file))
      data)))

(defun lispm-eco-lint-write-baseline (file findings)
  "Write sorted finding keys from FINDINGS to lisp-data FILE."
  (let ((keys (sort (delete-dups (mapcar #'lispm-eco-lint-finding-key findings))
                    #'string<)))
    (with-temp-file file
      (insert ";; -*- lisp-data -*-\n")
      (insert ";; Baseline for scripts/check-ecosystem-boundaries.el\n")
      (insert "(\n")
      (dolist (key keys)
        (insert (format " %S\n" key)))
      (insert ")\n"))
    (length keys)))

(defun lispm-eco-lint--parse-cli-args (args)
  "Parse CLI ARGS into plist `(:root :baseline :write-baseline :strict)'."
  (let ((root lispm-eco-lint--default-root)
        (baseline nil)
        (write-baseline nil)
        (strict nil))
    (while args
      (let ((arg (pop args)))
        (cond
         ((equal arg "--") nil)
         ((equal arg "--root")
          (setq root (or (pop args) (error "--root requires a directory"))))
         ((equal arg "--baseline")
          (setq baseline (or (pop args) (error "--baseline requires a file"))))
         ((equal arg "--write-baseline")
          (setq write-baseline (or (pop args) (error "--write-baseline requires a file"))))
         ((equal arg "--strict")
          (setq strict t))
         (t (error "Unknown argument: %s" arg)))))
    (list :root root
          :baseline baseline
          :write-baseline write-baseline
          :strict strict)))

(defun lispm-ecosystem-boundaries-batch-and-exit ()
  "CLI entrypoint: run ecosystem boundary lint and exit 0 or 1."
  (let* ((opts (lispm-eco-lint--parse-cli-args command-line-args-left))
         (root (plist-get opts :root))
         (baseline-file (plist-get opts :baseline))
         (write-file (plist-get opts :write-baseline))
         (strict (plist-get opts :strict)))
    (setq command-line-args-left nil)
    (unless (file-directory-p root)
      (princ (format "check-ecosystem-boundaries: ERROR: root directory does not exist: %s\n"
                     root)
             #'external-debugging-output)
      (kill-emacs 1))
    (let* ((report (lispm-eco-lint-scan root))
           (findings (plist-get report :findings))
           (repos (plist-get report :repos))
           (files (plist-get report :files)))
      (when write-file
        (let ((n (lispm-eco-lint-write-baseline write-file findings)))
          (princ (format "check-ecosystem-boundaries: wrote %d baseline entries to %s (%d repos, %d files)\n"
                         n write-file (length repos) files))
          (kill-emacs 0)))
      (let* ((use-baseline (and baseline-file (not strict)))
             (partition (when use-baseline
                          (lispm-eco-lint-apply-baseline
                           findings (lispm-eco-lint-read-baseline baseline-file))))
             (active (if use-baseline (plist-get partition :new) findings))
             (known (if use-baseline (plist-get partition :known) nil))
             (stale (if use-baseline (plist-get partition :stale-keys) nil)))
        (dolist (f active)
          (princ (format "%s\n" (lispm-eco-lint-format-finding f))
                 #'external-debugging-output))
        (when stale
          (princ (format "INFO: %d baseline entries are now resolved and can be pruned.\n"
                         (length stale))))
        (if (null active)
            (progn
              (princ (format "check-ecosystem-boundaries: OK (%d repos, %d files, 0 new findings%s)\n"
                             (length repos) files
                             (if use-baseline
                                 (format ", %d baselined" (length known))
                               "")))
              (kill-emacs 0))
          (let ((active-counts (lispm-eco-lint--count-by-kind active)))
            (princ (format "check-ecosystem-boundaries: FAILED (%d repos, %d files; %d private-leak, %d duplicate-provide, %d legacy-package-requires%s)\n"
                           (length repos) files
                           (plist-get active-counts :private-leak)
                           (plist-get active-counts :duplicate-provide)
                           (plist-get active-counts :legacy-package-requires)
                           (if use-baseline
                               (format "; %d total with %d baselined"
                                       (length findings) (length known))
                             (format "; total %d" (length findings))))
                   #'external-debugging-output)
            (kill-emacs 1)))))))

(provide 'check-ecosystem-boundaries)
;;; check-ecosystem-boundaries.el ends here
