;;; backend.el --- Dedicated batch document owner -*- lexical-binding: t; -*-
;; SPDX-License-Identifier: AGPL-3.0-or-later
(defvar lispm-lapp--instances (make-hash-table :test 'equal))
(require 'json)
(defvar lispm-lapp-id "org.lispm.esl")
(defvar lispm-lapp-support (getenv "LISPM_ESL_SUPPORT"))
(load (expand-file-name "core.el" (file-name-directory load-file-name)) nil t)
(puthash lispm-lapp-id (list :owner (emacs-pid)) lispm-lapp--instances)
(defun esl-answer (row)
  (let ((json-null nil)) (princ (json-encode row)))
  (terpri))
(let* ((token (esl-session)) (doc (esl-create token (getenv "LISPM_ESL_DOCUMENT")))
       (coding-system-for-read 'utf-8-unix) (coding-system-for-write 'utf-8-unix))
  (esl-answer (list :application lispm-lapp-id :runtime esl-runtime :document doc
                    :capability (esl-capability token)))
  (condition-case nil
      (while t
        (let ((line (read-from-minibuffer "")))
          (condition-case nil
              (let ((result (esl-dispatch (json-parse-string line :object-type 'plist) (getenv "LISPM_ESL_DOCUMENT"))))
                (with-current-buffer (esl-buffer token doc)
                  (when (buffer-modified-p) (esl-checkpoint)))
                (esl-answer result))
            (error (esl-answer '(:error "denied-or-conflict"))))))
    (end-of-file nil)))
