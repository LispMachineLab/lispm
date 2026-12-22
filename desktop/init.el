;;; init.el --- Transition shim for split lispm-desktop -*- lexical-binding: t; -*-
;; SPDX-License-Identifier: AGPL-3.0-or-later

(let* ((this-dir (file-name-directory (or load-file-name buffer-file-name)))
       (parent (file-name-directory (directory-file-name (file-name-directory (directory-file-name this-dir)))))
       (target (expand-file-name "lispm-desktop/init.el" parent)))
  ;; Bootstrap split sibling repos if not yet present.
  (load (expand-file-name "lisp/lispm-desktop.el" this-dir) nil 'nomessage)
  ;; Update install.sh-managed shims so the next startup loads lispm-desktop directly.
  (dolist (name '("early-init.el" "init.el"))
    (let ((shim (expand-file-name name user-emacs-directory)))
      (when (file-writable-p shim)
        (with-temp-buffer
          (insert-file-contents shim)
          (when (and (search-forward ";; Managed by LispM install.sh" nil t)
                     (progn (goto-char (point-min))
                            (search-forward "../sys/lispm/desktop/" nil t)))
            (replace-match "../sys/lispm-desktop/" t t)
            (write-region (point-min) (point-max) shim nil 'quiet))))))
  (when (file-readable-p target)
    (load target nil 'nomessage)))
;;; init.el ends here
