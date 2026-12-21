;;; native-desktop.el --- Attach services to the original desktop -*- lexical-binding: t; -*-
;; SPDX-License-Identifier: AGPL-3.0-or-later
;; Loaded after the original init.el, never as a substitute for it.
(load (expand-file-name "native-peer.el" (file-name-directory load-file-name)) nil t)

(defun iv-desktop-quit (original &optional arg restart)
  ;; The supervisor requests cooperative shutdown in each runtime.
  ;; Keep upstream save alerts during that request and leave restarts alone.
  (if (or iv-session-shutting-down restart (not iv-session-root))
      (funcall original arg restart)
    (iv-system-shutdown)))

(iv-native-start "desktop" "desktop")
(advice-add 'save-buffers-kill-emacs :around #'iv-desktop-quit '((depth . -100)))
;; Application clients remain available explicitly. Original menu commands,
;; Finder, Settings, app creation and local editor windows retain their
;; upstream implementations and ownership.
(load (expand-file-name "app-client.el" lds-dir) nil t)

;; Keep original panels. Serialize the three supported preferences at the host.
(defvar iv-desktop-version nil)
(defvar iv-desktop-writing nil)
(defun iv-desktop-settings-result (row)
  (when-let* ((state (plist-get row :preferences)))
    (setq iv-desktop-writing nil)
    (if-let* ((version (plist-get state :version)))
        (unless (equal version iv-desktop-version)
          (setq iv-desktop-version version)
          (dolist (entry '((lispm-desktop-color . :color)
                           (lispm-desktop-start-as . :startup)
                           (lispm-desktop-editing-style . :editing)))
            (let ((value (plist-get state (cdr entry))))
              (set (car entry) (if (eq (cdr entry) :color) value (intern-soft value))))))
      (setq iv-desktop-version nil)
      (message "Settings update unconfirmed (%s). Refresh before retry." (plist-get state :error)))))
(defun iv-desktop-save (original variable value)
  (let ((key (cdr (assq variable '((lispm-desktop-color . "color")
                                    (lispm-desktop-start-as . "startup")
                                    (lispm-desktop-editing-style . "editing"))))))
    (if (not key) (funcall original variable value)
      (unless (and iv-desktop-version (not iv-desktop-writing)
                   (lds-send (list :method "native.sync" :frames (iv-frame-snapshot)
                                   :write (list :key key :value (if (and value (symbolp value)) (symbol-name value) value) :version iv-desktop-version))))
        (user-error "Settings service busy or unavailable. Retry after refresh"))
      (setq iv-desktop-writing t iv-desktop-version nil)
      value)))
(with-eval-after-load 'lispm-desktop-settings
  (advice-add 'lispm-desktop-settings--save :around #'iv-desktop-save))

(add-to-list 'load-path (expand-file-name "esl" (file-name-directory load-file-name)))
(defun esl-open-isolated-textedit ()
  "Request a dedicated, separately authorized TextEdit process."
  (interactive)
  (iv-session-command "textedit.open"))
