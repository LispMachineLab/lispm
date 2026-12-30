;;; lispm-umbrella-test.el --- Tests for thin lispm umbrella manifest and loader -*- lexical-binding: t; -*-

;; Copyright (C) 2026  Ryan.K
;; SPDX-License-Identifier: AGPL-3.0-or-later

;;; Commentary:

;; Verifies `components.eld' manifest integrity, sibling `load-path'
;; precedence (`lispm-kernel/lisp' ahead of `lispm-agent/lisp'), and
;; automatic bootstrap of sibling `lispm-agent' from the thin `lisp/lispm.el'
;; entrypoint.

;;; Code:

(require 'ert)
(require 'cl-lib)
(require 'subr-x)

(defvar lispm-umbrella--bootstrap-only)
(let ((lispm-umbrella--bootstrap-only t))
  (require 'lispm))

(defun lispm-umbrella-test--git (dir &rest args)
  "Run git ARGS inside DIR with signing disabled and signal on failure."
  (let ((status (apply #'call-process "git" nil nil nil
                       "-c" "commit.gpgsign=false" "-c" "tag.gpgSign=false"
                       "-C" dir args)))
    (unless (zerop status)
      (error "git %S failed in %s with status %d" args dir status))))

(defun lispm-umbrella-test--make-bare-repo (origin-root name files tag)
  "Create a bare git repo NAME.git under ORIGIN-ROOT/LispMachineLab with FILES at TAG."
  (let* ((work (make-temp-file (format "lispm-umbrella-work-%s-" name) t))
         (bare (expand-file-name (format "LispMachineLab/%s.git" name) origin-root)))
    (unwind-protect
        (progn
          (make-directory (file-name-directory bare) t)
          (lispm-umbrella-test--git work "init" "-q" "-b" "main")
          (lispm-umbrella-test--git work "config" "user.name" "Test")
          (lispm-umbrella-test--git work "config" "user.email" "test@example.com")
          (dolist (entry files)
            (let ((path (expand-file-name (car entry) work)))
              (make-directory (file-name-directory path) t)
              (with-temp-file path (insert (cdr entry)))))
          (lispm-umbrella-test--git work "add" ".")
          (lispm-umbrella-test--git work "commit" "-q" "-m" (format "Release %s" tag))
          (lispm-umbrella-test--git work "tag" tag)
          (unless (zerop (call-process "git" nil nil nil "clone" "-q" "--bare" work bare))
            (error "Failed to create bare repo %s" bare)))
      (delete-directory work t))
    bare))

(ert-deftest lispm-umbrella-test-manifest-schema ()
  "Verify `components.eld' lists all four split component repositories."
  (let* ((manifest (lispm-umbrella-manifest))
         (components (lispm-umbrella-components)))
    (should (stringp (plist-get manifest :version)))
    (dolist (name '(lispm-ui lispm-kernel lispm-agent lispm-desktop))
      (let ((spec (alist-get name components)))
        (should spec)
        (should (string-prefix-p "LispMachineLab/" (plist-get spec :repo)))
        (should (string-match-p
                 "\\`v[0-9]+\\.[0-9]+\\.[0-9]+\\(?:-beta\\.\\(?:0\\|[1-9][0-9]*\\)\\)?\\'"
                 (plist-get spec :tag)))
        (should (stringp (plist-get spec :lisp-dir)))))))

(ert-deftest lispm-umbrella-test-load-path-precedence ()
  "Umbrella `lisp/' is removed and `lispm-kernel/lisp' precedes `lispm-agent/lisp'."
  (let* ((root (make-temp-file "lispm-umbrella-lp-" t))
         (umbrella (expand-file-name "lispm" root))
         (umbrella-lisp (expand-file-name "lisp" umbrella))
         (kernel-lisp (expand-file-name "lispm-kernel/lisp" root))
         (agent-lisp (expand-file-name "lispm-agent/lisp" root)))
    (unwind-protect
        (progn
          (make-directory umbrella-lisp t)
          (make-directory kernel-lisp t)
          (make-directory agent-lisp t)
          (let ((result-path
                 (let ((load-path (list umbrella-lisp)))
                   (lispm-umbrella-setup-load-path umbrella)
                   load-path)))
            (should-not (member umbrella-lisp result-path))
            (should (member kernel-lisp result-path))
            (should (member agent-lisp result-path))
            (should (< (seq-position result-path kernel-lisp #'equal)
                       (seq-position result-path agent-lisp #'equal)))))
      (delete-directory root t))))

(ert-deftest lispm-umbrella-test-load-path-case-tolerant-removal ()
  "Case-tolerant `load-path' removal strips umbrella `lisp/' across variants."
  (let* ((root (make-temp-file "lispm-umbrella-case-" t))
         (umbrella (expand-file-name "lispm" root))
         (umbrella-lisp (expand-file-name "lisp" umbrella))
         (agent-lisp (expand-file-name "lispm-agent/lisp" root)))
    (unwind-protect
        (progn
          (make-directory umbrella-lisp t)
          (make-directory agent-lisp t)
          ;; Existing directory with trailing-slash/relative variant matched via `file-equal-p'.
          (let ((variant (concat umbrella "/./lisp/")))
            (let ((load-path (list variant)))
              (lispm-umbrella-setup-load-path umbrella)
              (should-not (member variant load-path))
              (should (member agent-lisp load-path))))
          ;; Non-existent Windows-style case-variant path matched under `windows-nt'.
          (let* ((system-type 'windows-nt)
                 (fake-root (expand-file-name "NonExistentWinRoot/lispm" root))
                 (fake-upper (expand-file-name "NONEXISTENTWINROOT/LISPM/LISP" root))
                 (load-path (list fake-upper)))
            (lispm-umbrella-setup-load-path fake-root)
            (should-not (member fake-upper load-path))))
      (delete-directory root t))))

(ert-deftest lispm-umbrella-test-skips-tramp-load-path-entries ()
  "Remote TRAMP `load-path' entries are never probed during umbrella setup."
  (let* ((root (make-temp-file "lispm-umbrella-tramp-" t))
         (umbrella (expand-file-name "lispm" root))
         (umbrella-lisp (expand-file-name "lisp" umbrella))
         (agent-lisp (expand-file-name "lispm-agent/lisp" root))
         (tramp-entry "/ssh:unreachable.invalid:/tmp")
         (orig-exists (symbol-function 'file-exists-p))
         (orig-equal (symbol-function 'file-equal-p))
         (probed nil))
    (unwind-protect
        (progn
          (make-directory umbrella-lisp t)
          (make-directory agent-lisp t)
          (cl-letf (((symbol-function 'file-exists-p)
                     (lambda (filename)
                       (when (equal filename tramp-entry)
                         (push (list 'file-exists-p filename) probed))
                       (funcall orig-exists filename)))
                    ((symbol-function 'file-equal-p)
                     (lambda (file1 file2)
                       (when (or (equal file1 tramp-entry)
                                 (equal file2 tramp-entry))
                         (push (list 'file-equal-p file1 file2) probed))
                       (funcall orig-equal file1 file2))))
            (let ((load-path (cons tramp-entry (cons umbrella-lisp load-path))))
              (lispm-umbrella-setup-load-path umbrella)
              (should-not probed)
              (should (member tramp-entry load-path))
              (should-not (member umbrella-lisp load-path))
              (should (member agent-lisp load-path)))))
      (delete-directory root t))))

(ert-deftest lispm-umbrella-test-bootstraps-missing-agent ()
  "Thin `lisp/lispm.el' bootstraps a missing sibling `lispm-agent' checkout."
  (skip-unless (executable-find "git"))
  (let* ((orig-root lispm-umbrella-root)
         (root (make-temp-file "lispm-umbrella-agent-" t))
         (origin (expand-file-name "origin" root))
         (sys (expand-file-name "sys" root))
         (umbrella (expand-file-name "lispm" sys)))
    (unwind-protect
        (progn
          (lispm-umbrella-test--make-bare-repo
           origin "lispm-agent"
           '(("lisp/lispm-agent.el" . ";; -*- lexical-binding: t; -*-\n(setq lispm-umbrella-test--agent-loaded t)\n(provide 'lispm-agent)\n"))
           "v0.31.3")
          (make-directory (expand-file-name "lisp" umbrella) t)
          (copy-file (expand-file-name "lisp/lispm.el" orig-root)
                     (expand-file-name "lisp/lispm.el" umbrella) t)
          (copy-file (expand-file-name "components.eld" orig-root)
                     (expand-file-name "components.eld" umbrella) t)
          (let* ((origin-url (concat "LISPM_GITHUB_URL=file://"
                                     (if (string-prefix-p "/" origin) "" "/")
                                     origin))
                 (process-environment (cons origin-url process-environment))
                 (load-path (cons (expand-file-name "lisp" umbrella) load-path))
                 (features (delq 'lispm-agent (copy-sequence features)))
                 (lispm-umbrella-auto-bootstrap t)
                 (lispm-umbrella--bootstrap-only nil))
            (defvar lispm-umbrella-test--agent-loaded nil)
            (setq lispm-umbrella-test--agent-loaded nil)
            (load (expand-file-name "lisp/lispm.el" umbrella) nil 'nomessage)
            (should lispm-umbrella-test--agent-loaded)
            (should (file-readable-p (expand-file-name "lispm-agent/lisp/lispm-agent.el" sys)))
            (should (member (expand-file-name "lispm-agent/lisp" sys) load-path))
            (should-not (member (expand-file-name "lisp" umbrella) load-path))))
      (setq lispm-umbrella-root orig-root)
      (delete-directory root t))))

(ert-deftest lispm-umbrella-test-prefers-sys-layout ()
  "`lispm-umbrella-setup-load-path' prefers `PARENT/sys/' when present."
  (let* ((root (make-temp-file "lispm-umbrella-sys-" t))
         (umbrella (expand-file-name "lispm" root))
         (umbrella-lisp (expand-file-name "lisp" umbrella))
         (sys (expand-file-name "sys" root))
         (sys-desktop (expand-file-name "lispm-desktop/lisp" sys))
         (sys-agent (expand-file-name "lispm-agent/lisp" sys))
         (sys-ui-core (expand-file-name "lispm-ui/src/core" sys))
         (sys-browser (expand-file-name "lispm-browser/lisp" sys)))
    (unwind-protect
        (progn
          (make-directory umbrella-lisp t)
          (make-directory (expand-file-name "lispm-desktop/lisp" root) t)
          (make-directory sys-desktop t)
          (make-directory sys-agent t)
          (make-directory sys-ui-core t)
          (make-directory sys-browser t)
          (let ((load-path (list umbrella-lisp)))
            (lispm-umbrella-setup-load-path umbrella)
            (should-not (member umbrella-lisp load-path))
            (should (member sys-desktop load-path))
            (should (member sys-agent load-path))
            (should (member sys-ui-core load-path))
            (should (member sys-browser load-path))))
      (delete-directory root t))))

(provide 'lispm-umbrella-test)
;;; lispm-umbrella-test.el ends here
