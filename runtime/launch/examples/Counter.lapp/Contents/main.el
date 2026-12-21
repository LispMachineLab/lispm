;;; main.el --- Managed local search -*- lexical-binding: t; -*-
;; SPDX-License-Identifier: AGPL-3.0-or-later
(let ((dir (or (car lispm-lapp-arguments) (read-directory-name "Local directory: ")))
      (pattern (or (cadr lispm-lapp-arguments) (read-string "Search for: ")))
      (buf (get-buffer-create "*Match Counter*")))
  (when (or (file-remote-p dir) (not (file-directory-p dir))) (error "Choose a local folder"))
  (pop-to-buffer buf)
  (special-mode)
  (lispm-lapp-attach)
  (let ((inhibit-read-only t)) (erase-buffer) (insert "Searching…"))
  (lispm-lapp-submit
   lispm-lapp-id 'search-files
   (list :files (list (file-name-as-directory (expand-file-name dir)))
         :pattern pattern :max-file-size 1048576 :max-matches 1000)
   (lambda (kind result)
     (when (and (buffer-live-p buf) (not (eq kind 'chunk)))
       (with-current-buffer buf
         (let ((inhibit-read-only t))
           (erase-buffer)
           (insert (if (eq kind 'success)
                       (format "%d matching entries (limit 1000) for %s in %s\n"
                               (length (plist-get result :items)) pattern dir)
                     (format "%s — %S" kind result)))))))))
