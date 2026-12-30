;;; lispm-desktop.el --- Transition shim for split lispm-desktop and lispm-agent -*- lexical-binding: t; -*-
;; SPDX-License-Identifier: AGPL-3.0-or-later

(require 'seq)
(require 'subr-x)

(defvar lispm-desktop-shim--bootstrap-only nil
  "When non-nil, only ensure the split checkouts without loading `lispm-desktop'.")

(let* ((shim-dir (file-name-directory (or load-file-name buffer-file-name)))
       (repo-root (file-name-directory
                   (directory-file-name
                    (file-name-directory (directory-file-name shim-dir)))))
       (umbrella-lisp (file-name-as-directory (expand-file-name "lisp" repo-root)))
       (parent (file-name-directory (directory-file-name repo-root)))
       (sys-dir (expand-file-name "sys" parent))
       (component-root
        (if (file-readable-p (expand-file-name "lispm-desktop/builtin/finder/lispm-finder.el" sys-dir))
            sys-dir
          parent))
       (desktop-dir (expand-file-name "lispm-desktop" component-root))
       (desktop-sentinel (expand-file-name "builtin/finder/lispm-finder.el" desktop-dir))
       (agent-dir (expand-file-name "lispm-agent" component-root))
       (agent-sentinel (expand-file-name "lisp/lispm-agent.el" agent-dir))
       (base-url (string-remove-suffix "/" (or (getenv "LISPM_GITHUB_URL") "https://github.com")))
       (same-dir-p
        (lambda (a b)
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
                      (equal norm-a norm-b))))))))
       (latest-tag
        (lambda (url)
          (when-let* ((git (executable-find "git")))
            (with-temp-buffer
              (when (zerop (call-process git nil t nil "ls-remote" "--tags" "--refs" url "v*"))
                (let (tags)
                  (goto-char (point-min))
                  (while (re-search-forward "refs/tags/\\(v[0-9]+\\.[0-9]+\\.[0-9]+\\)\r?$" nil t)
                    (push (match-string 1) tags))
                  (car (sort tags (lambda (a b) (version< (substring b 1) (substring a 1)))))))))))
       (ensure-repo
        (lambda (name dir sentinel)
          (let ((url (concat base-url "/LispMachineLab/" name ".git"))
                (git (executable-find "git"))
                (tag nil))
            (cond
             ((file-readable-p sentinel))
             ((not git)
              (message "LispM: `git' not found in PATH; cannot bootstrap %s" name))
             ((file-directory-p (expand-file-name ".git" dir))
              (when (and (string-empty-p
                          (with-temp-buffer
                            (call-process git nil t nil "-C" dir "status"
                                          "--porcelain" "--untracked-files=no")
                            (string-trim (buffer-string))))
                         (setq tag (funcall latest-tag url))
                         (zerop (call-process git nil nil nil "-C" dir "fetch" "-q" "--tags" "origin")))
                (call-process git nil nil nil "-C" dir "merge" "-q" "--ff-only" tag)))
             ((not (file-exists-p dir))
              (setq tag (funcall latest-tag url))
              (let ((args (if tag
                              (list "clone" "-q" "--depth" "1" "--branch" tag url dir)
                            (list "clone" "-q" "--depth" "1" url dir))))
                (when (and (zerop (apply #'call-process git nil nil nil args)) tag)
                  (call-process git nil nil nil "-C" dir "remote" "set-branches" "origin" "main")
                  (call-process git nil nil nil "-C" dir "checkout" "-q" "-B" "main")))))))))
  (funcall ensure-repo "lispm-desktop" desktop-dir desktop-sentinel)
  (unless (file-readable-p desktop-sentinel)
    (error "LispM split migration requires lispm-desktop >= v0.31.0; run install.sh or install.ps1"))
  ;; Also bootstrap sibling lispm-agent when absent (thin umbrella has no agent sources).
  (funcall ensure-repo "lispm-agent" agent-dir agent-sentinel)
  (let ((legacy-dirs
         (cons shim-dir
               (cons umbrella-lisp
                     (mapcar (lambda (rel) (expand-file-name rel repo-root))
                             '("sdk" "runtime/auth" "runtime/kernel/lisp" "runtime/security"
                               "builtin/finder" "builtin/stickies" "agent/lisp"))))))
    (setq load-path
          (seq-remove (lambda (d)
                        (and (stringp d)
                             (seq-some (lambda (legacy) (funcall same-dir-p d legacy))
                                       legacy-dirs)))
                      load-path)))
  ;; Add layered lispm-ui/src/* subdirectories when present.
  (let ((ui-src (expand-file-name "lispm-ui/src" component-root)))
    (when (file-directory-p ui-src)
      (dolist (sub (directory-files ui-src t "\\`[^.]"))
        (when (file-directory-p sub)
          (add-to-list 'load-path sub)))))
  ;; Keep lispm-kernel/lisp ahead of lispm-agent/lisp.
  (dolist (rel '("lispm-ui" "lispm-browser/lisp"
                 "lispm-kernel/runtime/auth" "lispm-kernel/runtime/security"
                 "lispm-auth" "lispm-security"
                 "lispm-agent/lisp" "lispm-kernel/lisp"
                 "lispm-desktop/builtin/finder" "lispm-desktop/builtin/stickies"
                 "lispm-desktop/lisp"))
    (let ((dir (expand-file-name rel component-root)))
      (when (file-directory-p dir)
        (add-to-list 'load-path dir))))
  (unless lispm-desktop-shim--bootstrap-only
    (let ((real (expand-file-name "lisp/lispm-desktop.el" desktop-dir)))
      (unless (file-readable-p real)
        (error "LispM moved to split repos; run install.sh or install.ps1"))
      (load real nil 'nomessage))))
;;; lispm-desktop.el ends here
