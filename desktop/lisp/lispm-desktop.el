;;; lispm-desktop.el --- Transition shim for split lispm-desktop -*- lexical-binding: t; -*-
;; SPDX-License-Identifier: AGPL-3.0-or-later

;; Thin compatibility bridge for monorepo checkouts (v0.29.x-v0.30.x) that
;; fast-forwarded after LispMachineLab/lispm was split into lispm-desktop,
;; lispm-agent, lispm-ui, and lispm-kernel.

(require 'seq)
(require 'subr-x)

(let* ((shim-dir (file-name-directory (or load-file-name buffer-file-name)))
       (repo-root (file-name-directory
                   (directory-file-name
                    (file-name-directory (directory-file-name shim-dir)))))
       (parent (file-name-directory (directory-file-name repo-root)))
       (base-url (or (getenv "LISPM_GITHUB_URL") "https://github.com"))
       (latest-tag
        (lambda (name)
          (with-temp-buffer
            (when (zerop (call-process "git" nil t nil "ls-remote" "--tags" "--refs"
                                       (format "%s/LispMachineLab/%s.git"
                                               (string-remove-suffix "/" base-url) name)
                                       "v*"))
              (let (tags)
                (goto-char (point-min))
                (while (re-search-forward "refs/tags/\\(v[0-9]+\\.[0-9]+\\.[0-9]+\\)$" nil t)
                  (push (match-string 1) tags))
                (car (sort tags (lambda (a b) (version< (substring b 1) (substring a 1))))))))))
       (ensure-repo
        (lambda (name sentinel)
          (let ((dir (expand-file-name name parent)))
            (cond
             ((file-readable-p (expand-file-name sentinel dir)) t)
             ((file-directory-p (expand-file-name ".git" dir))
              (let ((tag (funcall latest-tag name)))
                (when (and tag
                           (string-empty-p
                            (with-temp-buffer
                              (call-process "git" nil t nil "-C" dir "status"
                                            "--porcelain" "--untracked-files=no")
                              (string-trim (buffer-string)))))
                  (call-process "git" nil nil nil "-C" dir "fetch" "-q" "--tags" "origin")
                  (call-process "git" nil nil nil "-C" dir "merge" "-q" "--ff-only" tag))))
             ((not (file-exists-p dir))
              (let* ((tag (funcall latest-tag name))
                     (url (format "%s/LispMachineLab/%s.git"
                                  (string-remove-suffix "/" base-url) name))
                     (args (if tag
                               (list "clone" "-q" "--depth" "1" "--branch" tag url dir)
                             (list "clone" "-q" "--depth" "1" url dir))))
                (unless (zerop (apply #'call-process "git" nil nil nil args))
                  (error "LispM split migration could not clone %s; run install.sh when online" name))
                (when tag
                  (call-process "git" nil nil nil "-C" dir "remote" "set-branches" "origin" "main")
                  (call-process "git" nil nil nil "-C" dir "checkout" "-q" "-B" "main")))))))))
  (funcall ensure-repo "lispm-ui" "lispm-ui.el")
  (funcall ensure-repo "lispm-kernel" "lisp/lispm-kernel.el")
  (funcall ensure-repo "lispm-desktop" "builtin/finder/lispm-finder.el")
  ;; Remove this shim directory from load-path before loading real lispm-desktop.
  (setq load-path
        (seq-remove (lambda (d)
                      (and (stringp d)
                           (equal (file-name-as-directory (expand-file-name d))
                                  (file-name-as-directory (expand-file-name shim-dir)))))
                    load-path))
  (dolist (rel '("lispm-ui"
                 "lispm-kernel/runtime/auth"
                 "lispm-kernel/lisp"
                 "lispm-kernel/runtime/security"
                 "lispm-desktop/builtin/finder"
                 "lispm-desktop/builtin/stickies"
                 "lispm-desktop/lisp"))
    (let ((dir (expand-file-name rel parent)))
      (when (file-directory-p dir)
        (add-to-list 'load-path dir))))
  (add-to-list 'load-path (expand-file-name "lisp" repo-root))
  (let ((real-desktop (expand-file-name "lispm-desktop/lisp/lispm-desktop.el" parent)))
    (unless (file-readable-p real-desktop)
      (error "LispM has moved to split repos; run curl -fsSL https://raw.githubusercontent.com/LispMachineLab/lispm-desktop/main/install.sh | sh"))
    (message "LispM: loading split lispm-desktop from %s (you can update your init.el load-path)"
             (file-name-directory real-desktop))
    (load real-desktop nil 'nomessage)))
;;; lispm-desktop.el ends here
