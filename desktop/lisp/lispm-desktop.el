;;; lispm-desktop.el --- Transition shim for split lispm-desktop -*- lexical-binding: t; -*-
;; SPDX-License-Identifier: AGPL-3.0-or-later

(require 'seq)
(require 'subr-x)

(let* ((shim-dir (file-name-directory (or load-file-name buffer-file-name)))
       (repo-root (file-name-directory
                   (directory-file-name
                    (file-name-directory (directory-file-name shim-dir)))))
       (parent (file-name-directory (directory-file-name repo-root)))
       (desktop-dir (expand-file-name "lispm-desktop" parent))
       (base-url (string-remove-suffix "/" (or (getenv "LISPM_GITHUB_URL") "https://github.com")))
       (url (concat base-url "/LispMachineLab/lispm-desktop.git")))
  (cond
   ((file-readable-p (expand-file-name "builtin/finder/lispm-finder.el" desktop-dir)))
   ((file-directory-p (expand-file-name ".git" desktop-dir))
    (when (string-empty-p
           (with-temp-buffer
             (call-process "git" nil t nil "-C" desktop-dir "status"
                           "--porcelain" "--untracked-files=no")
             (string-trim (buffer-string))))
      (call-process "git" nil nil nil "-C" desktop-dir "pull" "-q" "--ff-only")))
   ((not (file-exists-p desktop-dir))
    (unless (zerop (call-process "git" nil nil nil "clone" "-q" "--depth" "1" url desktop-dir))
      (error "LispM split migration could not clone lispm-desktop; run install.sh when online"))))
  (setq load-path
        (seq-remove (lambda (d)
                      (and (stringp d)
                           (equal (file-name-as-directory (expand-file-name d))
                                  (file-name-as-directory (expand-file-name shim-dir)))))
                    load-path))
  (dolist (rel '("lispm-ui" "lispm-kernel/runtime/auth" "lispm-kernel/lisp"
                 "lispm-kernel/runtime/security" "lispm-desktop/builtin/finder"
                 "lispm-desktop/builtin/stickies" "lispm-desktop/lisp"))
    (let ((dir (expand-file-name rel parent)))
      (when (file-directory-p dir)
        (add-to-list 'load-path dir))))
  (add-to-list 'load-path (expand-file-name "lisp" repo-root))
  (let ((real (expand-file-name "lisp/lispm-desktop.el" desktop-dir)))
    (unless (file-readable-p real)
      (error "LispM moved to split repos; run curl -fsSL https://raw.githubusercontent.com/LispMachineLab/lispm-desktop/main/install.sh | sh"))
    (load real nil 'nomessage)))
;;; lispm-desktop.el ends here
