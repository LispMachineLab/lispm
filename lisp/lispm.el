;;; lispm.el --- Thin umbrella entrypoint for LispM components  -*- lexical-binding: t; -*-

;; Copyright (C) 2026  Ryan.K

;; Author: Ryan.K
;; URL: https://github.com/LispMachineLab/lispm
;; Version: 0.33.0
;; Package-Requires: ((emacs "30.1"))
;; Keywords: tools, ai
;; SPDX-License-Identifier: AGPL-3.0-or-later

;; This file is not part of GNU Emacs.

;; This program is free software; you can redistribute it and/or modify
;; it under the terms of the GNU Affero General Public License as published
;; by the Free Software Foundation, either version 3 of the License, or
;; (at your option) any later version.

;; This program is distributed in the hope that it will be useful,
;; but WITHOUT ANY WARRANTY; without even the implied warranty of
;; MERCHANTABILITY or FITNESS FOR A PARTICULAR PURPOSE.  See the
;; GNU Affero General Public License for more details.

;; You should have received a copy of the GNU Affero General Public License
;; along with this program.  If not, see <https://www.gnu.org/licenses/>.

;;; Commentary:

;; Thin umbrella loader for `LispMachineLab/lispm'.
;; Reads `components.eld', puts sibling `lispm-*' component directories on
;; `load-path' (with `lispm-kernel/lisp' ahead of `lispm-agent/lisp'), and
;; delegates `(require 'lispm)' to `lispm-agent' when present.

;;; Code:

(require 'seq)
(require 'subr-x)

(defconst lispm-umbrella-root
  (file-name-directory
   (directory-file-name
    (file-name-directory (or load-file-name buffer-file-name))))
  "Root directory of the `lispm' umbrella repository.")

(defvar lispm-umbrella-auto-bootstrap t
  "When non-nil, clone a missing sibling `lispm-agent' checkout on demand.")

(defvar lispm-umbrella--bootstrap-only nil
  "When non-nil, only configure `load-path' without loading `lispm-agent'.")

(defun lispm-umbrella-manifest (&optional root)
  "Read and return the parsed `components.eld' plist under ROOT."
  (let ((file (expand-file-name "components.eld" (or root lispm-umbrella-root))))
    (with-temp-buffer
      (insert-file-contents file)
      (goto-char (point-min))
      (read (current-buffer)))))

(defun lispm-umbrella-components (&optional root)
  "Return the component alist from `components.eld' under ROOT."
  (plist-get (lispm-umbrella-manifest root) :components))

(defun lispm-umbrella--same-dir-p (a b)
  "Return non-nil when directory paths A and B refer to the same location."
  (let ((ha (find-file-name-handler a 'file-remote-p))
        (hb (find-file-name-handler b 'file-remote-p)))
    (when (and (eq ha hb)
               (or (null ha)
                   (equal (file-remote-p a) (file-remote-p b))))
      (or (and (file-exists-p a) (file-exists-p b) (file-equal-p a b))
          (let ((norm-a (file-name-as-directory (expand-file-name a)))
                (norm-b (file-name-as-directory (expand-file-name b))))
            (if (memq system-type '(windows-nt ms-dos cygwin))
                (string-equal-ignore-case norm-a norm-b)
              (equal norm-a norm-b)))))))

(defun lispm-umbrella--latest-tag (url)
  "Return the highest semver `vX.Y.Z' tag on git remote URL, or nil."
  (when-let* ((git (executable-find "git")))
    (with-temp-buffer
      (when (zerop (call-process git nil t nil "ls-remote" "--tags" "--refs" url "v*"))
        (let (tags)
          (goto-char (point-min))
          (while (re-search-forward "refs/tags/\\(v[0-9]+\\.[0-9]+\\.[0-9]+\\)\r?$" nil t)
            (push (match-string 1) tags))
          (car (sort tags (lambda (a b) (version< (substring b 1) (substring a 1))))))))))

(defun lispm-umbrella-ensure-checkout (parent name sentinel &optional repo)
  "Ensure sibling checkout NAME exists under PARENT containing SENTINEL.
REPO defaults to `LispMachineLab/NAME'.  Return the checkout directory."
  (let* ((dir (expand-file-name name parent))
         (sentinel-file (expand-file-name sentinel dir))
         (base-url (string-remove-suffix "/" (or (getenv "LISPM_GITHUB_URL") "https://github.com")))
         (url (concat base-url "/" (or repo (concat "LispMachineLab/" name)) ".git"))
         (git (executable-find "git"))
         (tag nil))
    (cond
     ((file-readable-p sentinel-file))
     ((not git)
      (message "LispM: `git' not found in PATH; cannot bootstrap %s" name))
     ((file-directory-p (expand-file-name ".git" dir))
      (when (and (string-empty-p
                  (with-temp-buffer
                    (call-process git nil t nil "-C" dir "status"
                                  "--porcelain" "--untracked-files=no")
                    (string-trim (buffer-string))))
                 (setq tag (lispm-umbrella--latest-tag url))
                 (zerop (call-process git nil nil nil "-C" dir "fetch" "-q" "--tags" "origin")))
        (call-process git nil nil nil "-C" dir "merge" "-q" "--ff-only" tag)))
     ((not (file-exists-p dir))
      (setq tag (lispm-umbrella--latest-tag url))
      (let ((args (if tag
                      (list "clone" "-q" "--depth" "1" "--branch" tag url dir)
                    (list "clone" "-q" "--depth" "1" url dir))))
        (when (and (zerop (apply #'call-process git nil nil nil args)) tag)
          (call-process git nil nil nil "-C" dir "remote" "set-branches" "origin" "main")
          (call-process git nil nil nil "-C" dir "checkout" "-q" "-B" "main")))))
    dir))

(defun lispm-umbrella--component-root (&optional root)
  "Return the directory holding sibling `lispm-*' checkouts for ROOT.
Prefers `PARENT/sys' when `install.sh''s isolated `sys/' layout is present
(containing `lispm-desktop' or `lispm-agent'), otherwise falls back to PARENT."
  (let* ((repo-root (or root lispm-umbrella-root))
         (parent (file-name-directory (directory-file-name repo-root)))
         (sys-dir (expand-file-name "sys" parent)))
    (if (or (file-directory-p (expand-file-name "lispm-desktop" sys-dir))
            (file-directory-p (expand-file-name "lispm-agent" sys-dir)))
        sys-dir
      parent)))

(defun lispm-umbrella-setup-load-path (&optional root)
  "Add sibling `lispm-*' component directories beside ROOT to `load-path'.
Removes ROOT's own umbrella `lisp/' directory from `load-path' so it never
shadows `lispm-agent/lisp/lispm.el', and places `lispm-kernel/lisp' ahead
of `lispm-agent/lisp'."
  (let* ((repo-root (or root lispm-umbrella-root))
         (umbrella-lisp (file-name-as-directory (expand-file-name "lisp" repo-root)))
         (component-root (lispm-umbrella--component-root repo-root)))
    (setq load-path
          (seq-remove (lambda (d)
                        (and (stringp d)
                             (lispm-umbrella--same-dir-p d umbrella-lisp)))
                      load-path))
    (let ((ui-src (expand-file-name "lispm-ui/src" component-root)))
      (when (file-directory-p ui-src)
        (dolist (sub (directory-files ui-src t "\\`[^.]"))
          (when (file-directory-p sub)
            (add-to-list 'load-path sub)))))
    ;; Order: add lower-priority paths first so `add-to-list' leaves
    ;; `lispm-kernel/lisp' ahead of `lispm-agent/lisp'.
    (dolist (rel '("lispm-ui"
                   "lispm-browser/lisp"
                   "lispm-kernel/runtime/auth"
                   "lispm-kernel/runtime/security"
                   "lispm-auth"
                   "lispm-security"
                   "lispm-agent/lisp"
                   "lispm-kernel/lisp"
                   "lispm-desktop/builtin/finder"
                   "lispm-desktop/builtin/stickies"
                   "lispm-desktop/lisp"))
      (let ((dir (expand-file-name rel component-root)))
        (when (file-directory-p dir)
          (add-to-list 'load-path dir))))))

(unless lispm-umbrella--bootstrap-only
  (let* ((component-root (lispm-umbrella--component-root lispm-umbrella-root))
         (agent-sentinel (expand-file-name "lispm-agent/lisp/lispm-agent.el" component-root)))
    (when (and lispm-umbrella-auto-bootstrap
               (not (locate-library "lispm-agent"))
               (not (file-readable-p agent-sentinel)))
      (lispm-umbrella-ensure-checkout component-root "lispm-agent" "lisp/lispm-agent.el"))
    (lispm-umbrella-setup-load-path lispm-umbrella-root)
    (when (locate-library "lispm-agent")
      (require 'lispm-agent))))

(provide 'lispm)
;;; lispm.el ends here
