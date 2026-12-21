;;; finder.el --- Independent original Finder in the presentation runtime -*- lexical-binding: t; -*-
;; SPDX-License-Identifier: AGPL-3.0-or-later
(defvar lds-folder-frame nil)
(defvar lds-last-folder nil)
(defvar lds-app-event nil)
(defvar lds-app-start 0)
(defun lds-folder-close (frame)
  (when (eq frame lds-folder-frame)
    (ignore-errors (delete-file lds-folder-state))
    (setq lds-folder-frame nil lds-last-folder nil lds-app-event "app.close")))
(add-hook 'delete-frame-functions #'lds-folder-close)

(defun lds-folder-show ()
  (require 'lispm-finder)
  (unless (frame-live-p lds-folder-frame)
    (setq lds-folder-frame (make-frame '((name . "Finder") (width . 78) (height . 32))))
    (with-selected-frame lds-folder-frame
      (let ((buf (lispm-finder--buffer)))
        (set-window-buffer (selected-window) buf)
        (with-current-buffer buf
          (setq-local lispm-finder-close-function
                      (lambda () (delete-frame lds-folder-frame)))
          (add-hook 'lispm-finder-rendered-hook #'lds-folder-save nil t)
          (lispm-finder--go "~")
          (lispm-finder--call-render)))))
  (select-frame-set-input-focus lds-folder-frame))

(defun lds-folder-request ()
  (interactive)
  (setq lds-app-start (float-time) lds-app-event "app.launch"))

(defun lds-session-status ()
  "Report the application registry and session admission sample."
  (interactive)
  (unless lds-app-event
    (setq lds-app-start (float-time) lds-app-event "status")))

(defun lds-app-receive (row)
  (when (equal (plist-get row :appEvent) "status")
    (message "RMR %s · active %s/8 · pending %s · %s"
             (plist-get row :rmr) (or (plist-get (plist-get row :slots) :active) "?")
             (plist-get row :pending) (mapconcat #'identity (plist-get row :apps) ", ")))
  (when (and (equal (plist-get row :appEvent) "app.launch")
             (< (- (float-time) lds-app-start) 2))
    (setq lds-app-start 0)
    (run-at-time 0 nil #'lds-folder-show)))

(keymap-local-set "C-c f" #'lds-folder-request)

;; Per-session data only. Restore navigation, never an operation or buffer.
(defvar lds-folder-state
  (expand-file-name "finder.json" (file-name-directory lds-endpoint)))
(defun lds-folder-local-p (path)
  (and (stringp path) (file-name-absolute-p path) (not (file-remote-p path))))
(defun lds-folder-save ()
  (when (and (frame-live-p lds-folder-frame) (lds-folder-local-p lispm-finder--directory)
             (not (getenv "LISPM_LDS_TEST")))
    (let ((tmp (concat lds-folder-state ".tmp")))
      (condition-case nil
          (let ((data (json-serialize
                       (list :directory lispm-finder--directory
                             :back (vconcat (seq-take (seq-filter #'lds-folder-local-p lispm-finder--back) 64))
                             :forward (vconcat (seq-take (seq-filter #'lds-folder-local-p lispm-finder--forward) 64))
                             :selected lispm-finder--selected) :null-object nil)))
            (unless (equal data lds-last-folder)
              (let ((coding-system-for-write 'utf-8-unix))
                (write-region data nil tmp nil 'silent))
              (rename-file tmp lds-folder-state t)
              (setq lds-last-folder data)))
        (error nil)))))
(defun lds-folder-restore ()
  (when (file-readable-p lds-folder-state)
    (condition-case err
        (let* ((state (with-temp-buffer
                        (insert-file-contents lds-folder-state)
                        (json-parse-buffer :object-type 'plist :array-type 'list :null-object nil)))
               (dir (plist-get state :directory)))
          (when (and (lds-folder-local-p dir) (file-directory-p dir))
            (lds-folder-show)
            (with-current-buffer (get-buffer lispm-finder-buffer-name)
              (setq lispm-finder--back (plist-get state :back)
                    lispm-finder--forward (plist-get state :forward))
              (lispm-finder--go dir nil (plist-get state :selected)))))
      (error (message "Finder state unavailable %s" err)))))
(when (getenv "LISPM_LDS_RESTORE") (run-at-time .5 nil #'lds-folder-restore))
