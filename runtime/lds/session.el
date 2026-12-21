;;; session.el --- Cooperative document-owner shutdown -*- lexical-binding: t; -*-
;; SPDX-License-Identifier: AGPL-3.0-or-later
(defvar iv-session-last nil)
(defvar iv-session-shutting-down nil)
(defvar iv-session-role nil)
(defvar iv-session-root nil)
(defun iv-session-tick ()
  (let ((path (expand-file-name (concat "shutdown-" iv-session-role) iv-session-root)))
    (when (and (file-readable-p path) (not (active-minibuffer-window)))
      (let ((token (with-temp-buffer (insert-file-contents path) (buffer-string))))
        (unless (equal token iv-session-last)
          (setq iv-session-last token)
          (condition-case err
              (progn
                ;; Keep the control frame hidden. Use a real app window for
                ;; prompts, or refuse unattended loss of modified documents.
                (when (and (display-graphic-p) (boundp 'iv-app-control))
                  (if-let* ((visible (seq-find
                                      (lambda (f) (and (not (eq f iv-app-control))
                                                       (eq t (frame-visible-p f))))
                                      (frame-list))))
                      (select-frame-set-input-focus visible)
                    (when (seq-some (lambda (b)
                                      (and (buffer-modified-p b)
                                           (buffer-local-value 'buffer-file-name b)))
                                    (buffer-list))
                      (user-error "Reopen the application to save its documents"))))
                (let ((iv-session-shutting-down t)) (save-buffers-kill-emacs)))
            ((quit error) (message "Session shutdown declined: %s" err)))
          ;; If Emacs is still running, a prompt or query hook refused exit.
          (let* ((target (expand-file-name (concat "decline-" iv-session-role) iv-session-root))
                 (tmp (concat target ".new")))
            (with-temp-file tmp (insert token))
            (rename-file tmp target t)))))))
(defun iv-session-start (role)
  (when-let* ((endpoint (getenv "LISPM_LDS_ENDPOINT")))
    (when (equal (file-name-nondirectory endpoint) "current")
      (setq iv-session-role role iv-session-root (file-name-directory endpoint))
      (run-at-time .2 .2 #'iv-session-tick))))
(defun iv-session-command (method)
  (unless iv-session-root (user-error "No supervised session"))
  (let ((buf (generate-new-buffer " *LispM session request*")))
    (make-process
     :name "LispM session" :buffer buf :noquery t :connection-type 'pipe
     :command (list "python3" "-IB" (expand-file-name "session_control.py"
                   (expand-file-name "runtime/lds" (getenv "LISPM_IV_ROOT")))
                   iv-session-root method)
     :sentinel (lambda (proc _)
                 (unless (process-live-p proc)
                   (message "%s" (with-current-buffer buf (buffer-string)))
                   (kill-buffer buf)))) ))
(defun iv-editor-open () (interactive) (iv-session-command "editor.open"))
(defun iv-system-shutdown () (interactive) (iv-session-command "shutdown"))
(defun iv-session-status () (interactive) (iv-session-command "status"))
