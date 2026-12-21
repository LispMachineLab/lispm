;;; settings.el --- Serialized settings access in Application Host -*- lexical-binding: t; -*-
;; SPDX-License-Identifier: AGPL-3.0-or-later
(require 'lispm-desktop-core)
(require 'lispm-desktop-surface)
(require 'lispm-desktop-start-as)
(defvar iv-settings-busy nil)
(defun iv-settings-version ()
  (with-temp-buffer
    (set-buffer-multibyte nil)
    (when (and custom-file (file-readable-p custom-file))
      (insert-file-contents-literally custom-file))
    (secure-hash 'sha256 (current-buffer))))
(defun iv-settings-snapshot ()
  (list :version (iv-settings-version)
        :color lispm-desktop-color
        :startup (symbol-name lispm-desktop-start-as)
        :editing (symbol-name lispm-desktop-editing-style)))
(defun iv-settings-request (row)
  (let* ((body (plist-get row :body)) (v (plist-get body :value)))
    (cond
     ((equal (plist-get row :op) "settings.read") (iv-settings-snapshot))
     ((or iv-settings-busy (not (equal (plist-get body :version) (iv-settings-version))))
      (list :error "conflict"))
     (t
      (let ((iv-settings-busy t))
        (require 'lispm-desktop-settings)
        (pcase (plist-get body :key)
          ("color"
           (unless (or (and (plist-member body :value) (null v))
                       (and (stringp v) (string-match-p "\\`#[[:xdigit:]]\\{6\\}\\'" v)))
             (error "Invalid color"))
           (lispm-desktop-settings--save 'lispm-desktop-color v))
          ("startup"
           (unless (member v '("desktop" "terminal")) (error "Invalid startup"))
           (lispm-desktop-settings--save 'lispm-desktop-start-as (intern v)))
          ("editing"
           (unless (member v '("emacs" "vim")) (error "Invalid editing style"))
           (lispm-desktop-settings--save 'lispm-desktop-editing-style (intern v)))
          (_ (error "Unsupported setting")))
        (iv-settings-snapshot))))))
(defun iv-settings-receive (proc row)
  (when (and (eq proc iv-app-link) (process-live-p proc))
    (let ((result (condition-case nil
                      (if (< (abs (- (float-time) (plist-get row :sent))) 1.5)
                          (iv-settings-request row) (list :error "expired"))
                    (error (list :error "invalid-or-unsaved")))))
      (process-send-string proc (concat (json-serialize
        (list :token (plist-get row :token) :settings result)) "\n")))))
(defun iv-settings-notify (&rest _)
  (when (and (bound-and-true-p iv-app-link) (process-live-p iv-app-link))
    (process-send-string iv-app-link
      (concat (json-serialize (list :changed (iv-settings-version))) "\n"))))
(with-eval-after-load 'lispm-desktop-settings
  (advice-add 'lispm-desktop-settings--save :after #'iv-settings-notify))
