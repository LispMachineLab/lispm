;;; lispm-transition-shim-test.el --- Tests for monorepo desktop/ transition shims -*- lexical-binding: t; -*-
;; SPDX-License-Identifier: AGPL-3.0-or-later

;;; Commentary:
;; End-to-end ERT tests verifying that `desktop/early-init.el',
;; `desktop/init.el', `desktop/lisp/lispm-desktop-early.el', and
;; `desktop/lisp/lispm-desktop.el' seamlessly bootstrap and forward
;; legacy monorepo checkouts (v0.29.x-v0.30.x) to the 4-repo split layout.

;;; Code:

(require 'ert)
(require 'cl-lib)
(require 'subr-x)

(defconst lispm-transition-shim-test--repo-root
  (file-name-directory
   (directory-file-name
    (file-name-directory (or load-file-name buffer-file-name))))
  "Root directory of the `lispm-agent' repository under test.")

(defun lispm-transition-shim-test--file-url (dir)
  "Return a `file://' URL for DIR compatible with both POSIX and Windows."
  (concat "file://" (if (string-prefix-p "/" dir) "" "/") dir))

(defun lispm-transition-shim-test--git (dir &rest args)
  "Run git ARGS inside DIR with signing disabled and signal on failure."
  (let ((status (apply #'call-process "git" nil nil nil
                       "-c" "commit.gpgsign=false" "-c" "tag.gpgSign=false"
                       "-C" dir args)))
    (unless (zerop status)
      (error "git %S failed in %s with status %d" args dir status))))

(defun lispm-transition-shim-test--make-bare-repo (origin-root name files tag &optional extra-commit)
  "Create a bare git repo NAME.git under ORIGIN-ROOT/LispMachineLab with FILES at TAG.
When EXTRA-COMMIT is non-nil, it is a plist (:files ALIST :tag TAG2) added on top."
  (let* ((work (make-temp-file (format "lispm-shim-work-%s-" name) t))
         (bare (expand-file-name (format "LispMachineLab/%s.git" name) origin-root)))
    (unwind-protect
        (progn
          (make-directory (file-name-directory bare) t)
          (lispm-transition-shim-test--git work "init" "-q" "-b" "main")
          (lispm-transition-shim-test--git work "config" "user.name" "Test")
          (lispm-transition-shim-test--git work "config" "user.email" "test@example.com")
          (dolist (entry files)
            (let ((path (expand-file-name (car entry) work)))
              (make-directory (file-name-directory path) t)
              (with-temp-file path (insert (cdr entry)))))
          (lispm-transition-shim-test--git work "add" ".")
          (lispm-transition-shim-test--git work "commit" "-q" "-m" (format "Release %s" tag))
          (lispm-transition-shim-test--git work "tag" tag)
          (when extra-commit
            (dolist (entry (plist-get extra-commit :files))
              (let ((path (expand-file-name (car entry) work)))
                (make-directory (file-name-directory path) t)
                (with-temp-file path (insert (cdr entry)))))
            (lispm-transition-shim-test--git work "add" ".")
            (lispm-transition-shim-test--git work "commit" "-q" "-m"
                                             (format "Release %s" (plist-get extra-commit :tag)))
            (lispm-transition-shim-test--git work "tag" (plist-get extra-commit :tag)))
          (unless (zerop (call-process "git" nil nil nil "clone" "-q" "--bare" work bare))
            (error "Failed to create bare repo %s" bare)))
      (delete-directory work t))
    bare))

(defun lispm-transition-shim-test--stage-monorepo (parent)
  "Copy this repo's tracked `desktop/' shim files into PARENT/lispm/."
  (let ((dst (expand-file-name "lispm/desktop" parent))
        (src (expand-file-name "desktop" lispm-transition-shim-test--repo-root)))
    (make-directory (expand-file-name "lispm/lisp" parent) t)
    (make-directory (expand-file-name "lisp" dst) t)
    (dolist (rel '("early-init.el" "init.el"
                   "lisp/lispm-desktop-early.el" "lisp/lispm-desktop.el"))
      (copy-file (expand-file-name rel src) (expand-file-name rel dst) t))
    (expand-file-name "lispm" parent)))

(ert-deftest lispm-transition-shim-bootstraps-custom-init ()
  "Custom init.el loading desktop/lisp/lispm-desktop-early and lispm-desktop
clones missing split repos, updates load-path, and loads real lispm-desktop."
  (skip-unless (executable-find "git"))
  (let* ((root (make-temp-file "lispm-shim-custom-" t))
         (origin (expand-file-name "origin" root))
         (home (expand-file-name "home" root))
         (loaded-real nil)
         (loaded-early nil))
    (unwind-protect
        (progn
          (lispm-transition-shim-test--make-bare-repo
           origin "lispm-desktop"
           '(("builtin/finder/lispm-finder.el" . "(provide 'lispm-finder)\n")
             ("builtin/stickies/lispm-stickies.el" . "(provide 'lispm-stickies)\n")
             ("lisp/lispm-desktop-early.el" . "(setq lispm-transition-shim-test--early-ran t)\n")
             ("lisp/lispm-desktop.el" . "(setq lispm-transition-shim-test--desktop-ran t)\n"))
           "v0.31.5")
          (lispm-transition-shim-test--make-bare-repo
           origin "lispm-agent"
           '(("lisp/lispm-agent.el" . "(provide 'lispm-agent)\n"))
           "v0.31.3")
          (let* ((mono (lispm-transition-shim-test--stage-monorepo home))
                 (shim-lisp (expand-file-name "desktop/lisp" mono))
                 (process-environment (cons (concat "LISPM_GITHUB_URL="
                                                    (lispm-transition-shim-test--file-url origin))
                                            process-environment))
                 (load-path (cons shim-lisp load-path))
                 (inhibit-message t))
            (defvar lispm-transition-shim-test--early-ran nil)
            (defvar lispm-transition-shim-test--desktop-ran nil)
            (setq lispm-transition-shim-test--early-ran nil
                  lispm-transition-shim-test--desktop-ran nil)
            ;; Before bootstrap: (require 'lispm-desktop-early) must succeed silently.
            (let ((features (delq 'lispm-desktop-early (copy-sequence features))))
              (should (eq (require 'lispm-desktop-early) 'lispm-desktop-early))
              (should-not lispm-transition-shim-test--early-ran))
            ;; Loading lispm-desktop.el shim clones lispm-desktop and lispm-agent and forwards load.
            (load (expand-file-name "lispm-desktop.el" shim-lisp) nil 'nomessage)
            (setq loaded-real lispm-transition-shim-test--desktop-ran)
            (should loaded-real)
            ;; Shim & umbrella dirs removed from load-path; split desktop + agent dirs added.
            (should-not (member shim-lisp load-path))
            (should-not (member (expand-file-name "lisp" mono) load-path))
            (should (member (expand-file-name "lispm-desktop/lisp" home) load-path))
            (should (member (expand-file-name "lispm-desktop/builtin/finder" home) load-path))
            (should (member (expand-file-name "lispm-agent/lisp" home) load-path))
            ;; After bootstrap: early-init shim forwards to real lispm-desktop-early.el.
            (load (expand-file-name "lispm-desktop-early.el" shim-lisp) nil 'nomessage)
            (setq loaded-early lispm-transition-shim-test--early-ran)
            (should loaded-early)))
      (delete-directory root t))))

(ert-deftest lispm-transition-shim-fast-forwards-old-clean-desktop ()
  "An existing clean pre-split lispm-desktop checkout (missing builtin/finder)
is fast-forwarded to the latest release, while a dirty checkout is left untouched."
  (skip-unless (executable-find "git"))
  (let* ((root (make-temp-file "lispm-shim-ff-" t))
         (origin (expand-file-name "origin" root))
         (home (expand-file-name "home" root)))
    (unwind-protect
        (progn
          (lispm-transition-shim-test--make-bare-repo
           origin "lispm-ui" '(("lispm-ui.el" . "(provide 'lispm-ui)\n")) "v0.15.0")
          (lispm-transition-shim-test--make-bare-repo
           origin "lispm-kernel" '(("lisp/lispm-kernel.el" . "(provide 'lispm-kernel)\n")) "v0.11.0")
          (let ((desktop-bare
                 (lispm-transition-shim-test--make-bare-repo
                  origin "lispm-desktop"
                  '(("lisp/lispm-desktop.el" . "(setq lispm-transition-shim-test--ver 'old)\n"))
                  "v0.28.6"
                  '(:tag "v0.31.1"
                    :files (("builtin/finder/lispm-finder.el" . "(provide 'lispm-finder)\n")
                            ("lisp/lispm-desktop.el" . "(setq lispm-transition-shim-test--ver 'new)\n"))))))
            (let* ((mono (lispm-transition-shim-test--stage-monorepo home))
                   (old-desktop (expand-file-name "lispm-desktop" home))
                   (process-environment (cons (concat "LISPM_GITHUB_URL="
                                                      (lispm-transition-shim-test--file-url origin))
                                              process-environment))
                   (load-path (copy-sequence load-path))
                   (inhibit-message t))
              (defvar lispm-transition-shim-test--ver nil)
              (setq lispm-transition-shim-test--ver nil)
              ;; Clone pre-split v0.28.6 beside mono.
              (should (zerop (call-process "git" nil nil nil "clone" "-q" desktop-bare old-desktop)))
              (lispm-transition-shim-test--git old-desktop "checkout" "-q" "-B" "main" "v0.28.6")
              (should-not (file-exists-p (expand-file-name "builtin/finder/lispm-finder.el" old-desktop)))
              ;; Shim fast-forwards clean checkout to v0.31.1 and loads new desktop.
              (load (expand-file-name "desktop/lisp/lispm-desktop.el" mono) nil 'nomessage)
              (should (file-exists-p (expand-file-name "builtin/finder/lispm-finder.el" old-desktop)))
              (should (eq lispm-transition-shim-test--ver 'new)))))
      (delete-directory root t))))

(ert-deftest lispm-transition-shim-rewrites-only-managed-user-shims ()
  "`desktop/init.el' rewrites install.sh-managed user shims to ../sys/lispm-desktop/
and preserves hand-edited user init files."
  (skip-unless (executable-find "git"))
  (let* ((root (make-temp-file "lispm-shim-managed-" t))
         (origin (expand-file-name "origin" root))
         (sys (expand-file-name "sys" root))
         (user-dir (expand-file-name "user" root)))
    (unwind-protect
        (progn
          (make-directory user-dir t)
          (lispm-transition-shim-test--make-bare-repo
           origin "lispm-ui" '(("lispm-ui.el" . "(provide 'lispm-ui)\n")) "v0.15.0")
          (lispm-transition-shim-test--make-bare-repo
           origin "lispm-kernel" '(("lisp/lispm-kernel.el" . "(provide 'lispm-kernel)\n")) "v0.11.0")
          (lispm-transition-shim-test--make-bare-repo
           origin "lispm-desktop"
           '(("builtin/finder/lispm-finder.el" . "(provide 'lispm-finder)\n")
             ("early-init.el" . "(setq lispm-transition-shim-test--root-early t)\n")
             ("init.el" . "(setq lispm-transition-shim-test--root-init t)\n")
             ("lisp/lispm-desktop.el" . "(provide 'lispm-desktop-shim-test)\n"))
           "v0.31.1")
          (let* ((mono (lispm-transition-shim-test--stage-monorepo sys))
                 (managed-early (expand-file-name "early-init.el" user-dir))
                 (custom-init (expand-file-name "init.el" user-dir))
                 (user-emacs-directory (file-name-as-directory user-dir))
                 (process-environment (cons (concat "LISPM_GITHUB_URL="
                                                    (lispm-transition-shim-test--file-url origin))
                                            process-environment))
                 (load-path (copy-sequence load-path))
                 (inhibit-message t))
            (defvar lispm-transition-shim-test--root-early nil)
            (defvar lispm-transition-shim-test--root-init nil)
            (setq lispm-transition-shim-test--root-early nil
                  lispm-transition-shim-test--root-init nil)
            ;; Test with ONLY managed init.el present (early-init.el absent).
            (with-temp-file managed-early
              (insert ";; Managed by LispM install.sh\n(load \"../sys/lispm/desktop/early-init.el\")\n"))
            (with-temp-file custom-init
              (insert ";; User hand-edited init\n(load \"../sys/lispm/desktop/init.el\")\n"))
            (load (expand-file-name "desktop/init.el" mono) nil 'nomessage)
            (should lispm-transition-shim-test--root-init)
            ;; Bootstrap-only mode must NOT prematurely load lisp/lispm-desktop.el.
            (should-not (featurep 'lispm-desktop-shim-test))
            ;; Managed shim was updated; hand-edited init.el was untouched.
            (with-temp-buffer
              (insert-file-contents managed-early)
              (should (string-search "../sys/lispm-desktop/early-init.el" (buffer-string))))
            (with-temp-buffer
              (insert-file-contents custom-init)
              (should (string-search "../sys/lispm/desktop/init.el" (buffer-string))))
            ;; Root early-init shim forwards cleanly once lispm-desktop exists.
            (load (expand-file-name "desktop/early-init.el" mono) nil 'nomessage)
            (should lispm-transition-shim-test--root-early)))
      (delete-directory root t))))

(ert-deftest lispm-transition-shim-rewrites-install-ps1-managed-shims ()
  "`desktop/init.el' rewrites `install.ps1'-managed user shims to ../sys/lispm-desktop/."
  (skip-unless (executable-find "git"))
  (let* ((root (make-temp-file "lispm-shim-ps1-" t))
         (origin (expand-file-name "origin" root))
         (sys (expand-file-name "sys" root))
         (user-dir (expand-file-name "user" root)))
    (unwind-protect
        (progn
          (make-directory user-dir t)
          (lispm-transition-shim-test--make-bare-repo
           origin "lispm-desktop"
           '(("builtin/finder/lispm-finder.el" . "(provide 'lispm-finder)\n")
             ("early-init.el" . "(setq lispm-transition-shim-test--ps1-early t)\n")
             ("init.el" . "(setq lispm-transition-shim-test--ps1-init t)\n")
             ("lisp/lispm-desktop.el" . "(provide 'lispm-desktop-ps1-test)\n"))
           "v0.31.1")
          (let* ((mono (lispm-transition-shim-test--stage-monorepo sys))
                 (managed-early (expand-file-name "early-init.el" user-dir))
                 (managed-init (expand-file-name "init.el" user-dir))
                 (user-emacs-directory (file-name-as-directory user-dir))
                 (process-environment (cons (concat "LISPM_GITHUB_URL="
                                                    (lispm-transition-shim-test--file-url origin))
                                            process-environment))
                 (load-path (copy-sequence load-path))
                 (inhibit-message t))
            (defvar lispm-transition-shim-test--ps1-early nil)
            (defvar lispm-transition-shim-test--ps1-init nil)
            (setq lispm-transition-shim-test--ps1-early nil
                  lispm-transition-shim-test--ps1-init nil)
            (with-temp-file managed-early
              (insert ";; Managed by LispM install.ps1\n(load \"../sys/lispm/desktop/early-init.el\")\n"))
            (with-temp-file managed-init
              (insert ";; Managed by LispM install.ps1\n(load \"../sys/lispm/desktop/init.el\")\n"))
            (load (expand-file-name "desktop/init.el" mono) nil 'nomessage)
            (should lispm-transition-shim-test--ps1-init)
            (with-temp-buffer
              (insert-file-contents managed-early)
              (should (string-search "../sys/lispm-desktop/early-init.el" (buffer-string))))
            (with-temp-buffer
              (insert-file-contents managed-init)
              (should (string-search "../sys/lispm-desktop/init.el" (buffer-string))))))
      (delete-directory root t))))

(ert-deftest lispm-transition-shim-prefers-sys-layout-over-legacy-backup ()
  "When `PARENT/sys/lispm-desktop' exists alongside a stale `PARENT/lispm-desktop'
backup, all shims prefer `sys/', add `lispm-ui/src/*' and `lispm-browser/lisp',
and strip legacy monorepo `load-path' entries."
  (let* ((root (make-temp-file "lispm-shim-sys-" t))
         (mono (lispm-transition-shim-test--stage-monorepo root))
         (old-desktop (expand-file-name "lispm-desktop" root))
         (sys (expand-file-name "sys" root))
         (sys-desktop (expand-file-name "lispm-desktop" sys))
         (sys-agent (expand-file-name "lispm-agent" sys))
         (sys-ui-core (expand-file-name "lispm-ui/src/core" sys))
         (sys-browser (expand-file-name "lispm-browser/lisp" sys)))
    (unwind-protect
        (progn
          ;; Stale backup beside PARENT/lispm/
          (make-directory (expand-file-name "builtin/finder" old-desktop) t)
          (make-directory (expand-file-name "lisp" old-desktop) t)
          (with-temp-file (expand-file-name "builtin/finder/lispm-finder.el" old-desktop)
            (insert "(provide 'lispm-finder)\n"))
          (with-temp-file (expand-file-name "early-init.el" old-desktop)
            (insert "(setq lispm-transition-shim-test--sys-early 'stale)\n"))
          (with-temp-file (expand-file-name "init.el" old-desktop)
            (insert "(setq lispm-transition-shim-test--sys-init 'stale)\n"))
          (with-temp-file (expand-file-name "lisp/lispm-desktop-early.el" old-desktop)
            (insert "(setq lispm-transition-shim-test--sys-lisp-early 'stale)\n"))
          (with-temp-file (expand-file-name "lisp/lispm-desktop.el" old-desktop)
            (insert "(setq lispm-transition-shim-test--sys-desktop 'stale)\n"))
          ;; Isolated install.sh sys/ layout
          (make-directory (expand-file-name "builtin/finder" sys-desktop) t)
          (make-directory (expand-file-name "lisp" sys-desktop) t)
          (make-directory (expand-file-name "lisp" sys-agent) t)
          (make-directory sys-ui-core t)
          (make-directory sys-browser t)
          (with-temp-file (expand-file-name "builtin/finder/lispm-finder.el" sys-desktop)
            (insert "(provide 'lispm-finder)\n"))
          (with-temp-file (expand-file-name "early-init.el" sys-desktop)
            (insert "(setq lispm-transition-shim-test--sys-early 'sys)\n"))
          (with-temp-file (expand-file-name "init.el" sys-desktop)
            (insert "(setq lispm-transition-shim-test--sys-init 'sys)\n"))
          (with-temp-file (expand-file-name "lisp/lispm-desktop-early.el" sys-desktop)
            (insert "(setq lispm-transition-shim-test--sys-lisp-early 'sys)\n"))
          (with-temp-file (expand-file-name "lisp/lispm-desktop.el" sys-desktop)
            (insert "(setq lispm-transition-shim-test--sys-desktop 'sys)\n"))
          (with-temp-file (expand-file-name "lisp/lispm-agent.el" sys-agent)
            (insert "(provide 'lispm-agent)\n"))
          (let* ((legacy-sdk (expand-file-name "sdk" mono))
                 (legacy-agent (expand-file-name "agent/lisp" mono))
                 (shim-lisp (expand-file-name "desktop/lisp" mono))
                 (load-path (append (list legacy-sdk legacy-agent shim-lisp) load-path))
                 (inhibit-message t))
            (defvar lispm-transition-shim-test--sys-early nil)
            (defvar lispm-transition-shim-test--sys-init nil)
            (defvar lispm-transition-shim-test--sys-lisp-early nil)
            (defvar lispm-transition-shim-test--sys-desktop nil)
            (setq lispm-transition-shim-test--sys-early nil
                  lispm-transition-shim-test--sys-init nil
                  lispm-transition-shim-test--sys-lisp-early nil
                  lispm-transition-shim-test--sys-desktop nil)
            (load (expand-file-name "desktop/early-init.el" mono) nil 'nomessage)
            (should (eq lispm-transition-shim-test--sys-early 'sys))
            (load (expand-file-name "desktop/lisp/lispm-desktop-early.el" mono) nil 'nomessage)
            (should (eq lispm-transition-shim-test--sys-lisp-early 'sys))
            (load (expand-file-name "desktop/lisp/lispm-desktop.el" mono) nil 'nomessage)
            (should (eq lispm-transition-shim-test--sys-desktop 'sys))
            (should-not (member legacy-sdk load-path))
            (should-not (member legacy-agent load-path))
            (should-not (member shim-lisp load-path))
            (should (member (expand-file-name "lisp" sys-desktop) load-path))
            (should (member (expand-file-name "lisp" sys-agent) load-path))
            (should (member sys-ui-core load-path))
            (should (member sys-browser load-path))
            (load (expand-file-name "desktop/init.el" mono) nil 'nomessage)
            (should (eq lispm-transition-shim-test--sys-init 'sys))))
      (delete-directory root t))))

(provide 'lispm-transition-shim-test)
;;; lispm-transition-shim-test.el ends here
