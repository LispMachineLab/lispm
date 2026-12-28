;;; lispm-ecosystem-boundaries-test.el --- Tests for ecosystem boundary lint -*- lexical-binding: t; -*-

;; Copyright (C) 2026  Ryan.K
;; SPDX-License-Identifier: AGPL-3.0-or-later

;;; Commentary:

;; ERT tests for `scripts/check-ecosystem-boundaries.el' verifying repo
;; discovery, cross-repo private (`--') leak detection, duplicate
;; `(provide '...)' detection, legacy `(lispm-sdk ...)' header checks,
;; and `--baseline' / `--strict' CLI behavior.

;;; Code:

(require 'ert)
(require 'cl-lib)
(require 'seq)
(require 'check-ecosystem-boundaries)

(defconst lispm-eco-test--script
  (expand-file-name
   "scripts/check-ecosystem-boundaries.el"
   (file-name-directory
    (directory-file-name
     (file-name-directory (or load-file-name buffer-file-name)))))
  "Absolute path to `scripts/check-ecosystem-boundaries.el'.")

(defun lispm-eco-test--write-files (root spec)
  "Create files under ROOT from SPEC alist of `(REL-PATH . CONTENT)'."
  (dolist (entry spec)
    (let ((path (expand-file-name (car entry) root)))
      (make-directory (file-name-directory path) t)
      (with-temp-file path
        (insert (cdr entry))))))

(defun lispm-eco-test--run-cli (&rest args)
  "Run the ecosystem boundary linter CLI with ARGS.
Return `(EXIT-CODE . OUTPUT)'."
  (with-temp-buffer
    (let ((code (apply #'call-process
                       (expand-file-name invocation-name invocation-directory)
                       nil (list t t) nil
                       "-Q" "--batch"
                       "-L" (file-name-directory lispm-eco-test--script)
                       "-l" lispm-eco-test--script
                       "-f" "lispm-ecosystem-boundaries-batch-and-exit"
                       "--" args)))
      (cons code (buffer-string)))))

(ert-deftest lispm-eco-lint-test-discover-repos-filters-worktrees-and-non-repos ()
  "Repo discovery keeps `lispm*' repos and skips worktrees and non-repos."
  (let ((root (make-temp-file "lispm-eco-discover-" t)))
    (unwind-protect
        (progn
          (lispm-eco-test--write-files
           root
           '(("lispm/lisp/lispm.el" . "(provide 'lispm)\n")
             ("lispm-ui/lispm-ui.el" . "(provide 'lispm-ui)\n")
             ("lispm-wt/.git" . "gitdir: /tmp/fake-worktree\n")
             ("lispm-wt/lispm-wt.el" . "(provide 'lispm-wt)\n")
             ("lispm-ext/nested/foo.el" . "(provide 'foo)\n")
             ("lispmachinelab.github.io/index.el" . "(provide 'site)\n")
             ("other-repo/other.el" . "(provide 'other)\n")))
          (let ((names (mapcar #'car (lispm-eco-lint-discover-repos root))))
            (should (equal names '("lispm" "lispm-ui")))))
      (delete-directory root t))))

(ert-deftest lispm-eco-lint-test-detects-private-leaks-duplicates-and-legacy-sdk ()
  "Scanner detects cross-repo `--' leaks, duplicate provides, and `lispm-sdk'."
  (let ((root (make-temp-file "lispm-eco-scan-" t)))
    (unwind-protect
        (progn
          (lispm-eco-test--write-files
           root
           '(("lispm-ui/lispm-ui.el" .
              ";;; lispm-ui.el --- UI -*- lexical-binding: t; -*-\n;; Package-Requires: ((emacs \"30.1\"))\n;;; Code:\n(defun lispm-ui--secret () 42)\n(cl-defstruct (lispm-ui--box (:conc-name lispm-ui--box-)) val)\n(defun lispm-ui-public () (lispm-ui--secret))\n(provide 'lispm-ui)\n(provide 'lispm-shared)\n")
             ("lispm-app/lisp/lispm-app.el" .
              ";;; lispm-app.el --- App -*- lexical-binding: t; -*-\n;; Package-Requires: ((emacs \"30.1\")\n;;                    (lispm-sdk \"0.15.0\"))\n;;; Code:\n;; Comment mentioning lispm-ui--secret is ignored.\n(defvar lispm-ui--secret)\n(defun lispm-app-run (b)\n  (list \"lispm-ui--secret\" (lispm-ui--secret) (lispm-ui--box-val b)))\n(provide 'lispm-app)\n(provide 'lispm-shared)\n")
             ("lispm-app/test/lispm-app-test.el" .
              "(defun lispm-app-test-fn () (lispm-ui--secret))\n(provide 'lispm-ui)\n")))
          (let* ((report (lispm-eco-lint-scan root))
                 (findings (plist-get report :findings))
                 (keys (mapcar #'lispm-eco-lint-finding-key findings))
                 (counts (plist-get report :counts)))
            (should (equal (plist-get report :repos) '("lispm-app" "lispm-ui")))
            (should (= (plist-get report :files) 2))
            (should (= (plist-get counts :private-leak) 2))
            (should (= (plist-get counts :duplicate-provide) 1))
            (should (= (plist-get counts :legacy-package-requires) 1))
            (should (member "private-leak|lispm-app|lisp/lispm-app.el|lispm-ui--secret" keys))
            (should (member "private-leak|lispm-app|lisp/lispm-app.el|lispm-ui--box-val" keys))
            (should (member "duplicate-provide|lispm-shared|lispm-app,lispm-ui" keys))
            (should (member "legacy-package-requires|lispm-app|lisp/lispm-app.el" keys))))
      (delete-directory root t))))

(ert-deftest lispm-eco-lint-test-baseline-and-strict-cli-modes ()
  "CLI supports `--write-baseline', `--baseline', and `--strict' modes."
  (let* ((root (make-temp-file "lispm-eco-cli-" t))
         (baseline (expand-file-name "baseline.eld" root)))
    (unwind-protect
        (progn
          (lispm-eco-test--write-files
           root
           '(("lispm-a/lispm-a.el" .
              "(defun lispm-a--internal () 1)\n(provide 'lispm-a)\n")
             ("lispm-b/lispm-b.el" .
              "(defun lispm-b-call () (lispm-a--internal))\n(provide 'lispm-b)\n")))
          ;; Strict mode fails on existing violation.
          (let ((res (lispm-eco-test--run-cli "--root" root "--strict")))
            (should (= (car res) 1))
            (should (string-search "[private-leak]" (cdr res))))
          ;; Write baseline succeeds.
          (let ((res (lispm-eco-test--run-cli "--root" root "--write-baseline" baseline)))
            (should (= (car res) 0))
            (should (file-readable-p baseline)))
          ;; Baseline mode passes with 0 new findings.
          (let ((res (lispm-eco-test--run-cli "--root" root "--baseline" baseline)))
            (should (= (car res) 0))
            (should (string-search "0 new findings, 1 baselined" (cdr res))))
          ;; Introducing a new violation fails even with baseline.
          (lispm-eco-test--write-files
           root
           '(("lispm-b/lispm-b-extra.el" .
              ";;; lispm-b-extra.el --- Extra -*- lexical-binding: t; -*-\n;; Package-Requires: ((lispm-sdk \"0.15.0\"))\n;;; Code:\n(provide 'lispm-b-extra)\n")))
          (let ((res (lispm-eco-test--run-cli "--root" root "--baseline" baseline)))
            (should (= (car res) 1))
            (should (string-search "[legacy-package-requires]" (cdr res))))
          ;; --strict overrides --baseline and reports all findings.
          (let ((res (lispm-eco-test--run-cli "--root" root "--baseline" baseline "--strict")))
            (should (= (car res) 1))
            (should (string-search "total 2" (cdr res)))))
      (delete-directory root t))))

(ert-deftest lispm-eco-lint-test-struct-defaults-and-extra-defining-forms ()
  "Track default `cl-defstruct' symbols, `defface', and `defvar-keymap'."
  (let ((root (make-temp-file "lispm-eco-struct-" t)))
    (unwind-protect
        (progn
          (lispm-eco-test--write-files
           root
           '(("lispm-core/lispm-core.el" .
              "(cl-defstruct lispm-core--node val)\n(cl-defstruct (lispm-core--pair (:constructor lispm-core--mk-pair) (:constructor lispm-core--mk-pair-2 (a b)) (:copier nil)) a b)\n(defface lispm-core--face nil \"Face.\")\n(defvar-keymap lispm-core--map)\n(provide 'lispm-core)\n")
             ("lispm-user/lispm-user.el" .
              "(defun lispm-user-fn (x)\n  (list (make-lispm-core--node :val x)\n        (lispm-core--node-p x)\n        (copy-lispm-core--node x)\n        (lispm-core--mk-pair)\n        (lispm-core--mk-pair-2 1 2)\n        (copy-lispm-core--pair x)\n        'lispm-core--face\n        lispm-core--map))\n(provide 'lispm-user)\n")))
          (let* ((report (lispm-eco-lint-scan root))
                 (keys (mapcar #'lispm-eco-lint-finding-key (plist-get report :findings))))
            (should (member "private-leak|lispm-user|lispm-user.el|make-lispm-core--node" keys))
            (should (member "private-leak|lispm-user|lispm-user.el|lispm-core--node-p" keys))
            (should (member "private-leak|lispm-user|lispm-user.el|copy-lispm-core--node" keys))
            (should (member "private-leak|lispm-user|lispm-user.el|lispm-core--mk-pair" keys))
            (should (member "private-leak|lispm-user|lispm-user.el|lispm-core--mk-pair-2" keys))
            (should-not (member "private-leak|lispm-user|lispm-user.el|copy-lispm-core--pair" keys))
            (should (member "private-leak|lispm-user|lispm-user.el|lispm-core--face" keys))
            (should (member "private-leak|lispm-user|lispm-user.el|lispm-core--map" keys))))
      (delete-directory root t))))

(ert-deftest lispm-eco-lint-test-nonexistent-root-fails-nonzero ()
  "Nonexistent `--root' signals an error in Lisp and exits non-zero in CLI."
  (let ((missing (expand-file-name "does-not-exist-lispm-root"
                                   (make-temp-name "/tmp/lispm-missing-"))))
    (should-error (lispm-eco-lint-scan missing))
    (let ((res (lispm-eco-test--run-cli "--root" missing)))
      (should (= (car res) 1))
      (should (string-search "root directory does not exist" (cdr res))))))

(provide 'lispm-ecosystem-boundaries-test)
;;; lispm-ecosystem-boundaries-test.el ends here
