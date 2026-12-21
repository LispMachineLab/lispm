;;; fixture.el --- Disposable graphical suspension probe -*- lexical-binding: t; -*-
;; SPDX-License-Identifier: AGPL-3.0-or-later
(require 'json)
(require 'cl-lib)
(defvar lds-test-dir (or (getenv "LISPM_LDS_TEST") (error "Test profile missing")))
(defvar lds-test-view (equal (bound-and-true-p lds-role) "viewer"))
(defvar lds-test-ticks 0)
(defvar lds-test-opens 0)
(defvar lds-test-directory nil)
(defvar lds-test-input nil)
(defvar lds-test-redraw nil)
(unless (and (display-graphic-p) (image-type-available-p 'svg))
  (error "Graphical Emacs and SVG required"))
(unless lds-test-view
  (require 'lispm-desktop)
  (lispm-desktop-set-look 'platinum)
  (set-window-buffer (selected-window) (lispm-desktop-buffer))
  (lispm-desktop--select nil)
  (lispm-desktop--render (selected-window))
  (with-current-buffer (get-buffer-create " *unsaved LDS probe*") (insert "survived"))
  (advice-add 'lispm-desktop-open :override (lambda (&rest _) (cl-incf lds-test-opens))))

(defun lds-test-report ()
  (let ((key (expand-file-name "key" lds-test-dir))
        (path (expand-file-name lds-role lds-test-dir)))
    (when (and lds-test-view (file-exists-p key))
      (let ((event (with-temp-buffer (insert-file-contents key) (buffer-string))))
        (delete-file key)
        (with-current-buffer lds-view
          (setq lds-test-input (cons (float-time) lds-draw-count))
          (cond
           ((string-prefix-p "click " event)
            (let ((xy (mapcar #'string-to-number (cdr (split-string event)))))
              (lds-mouse (list 'mouse-1 (list (get-buffer-window lds-view t) 1
                                              '(0 . 0) 0 nil nil nil lds-image
                                              (cons (car xy) (cadr xy)))))))
           ((equal event "navigate")
            (with-selected-frame lds-folder-frame
              (with-current-buffer (lispm-finder--buffer)
                (lispm-finder--select "probe")
                (lispm-finder-open)
                (setq lds-test-directory (equal lispm-finder--directory (expand-file-name "~/probe/")))
                (lispm-finder-back))))
           (t (call-interactively (lookup-key (current-local-map)
                                               (if (equal event "next") [down] [return]))))))))
    (redisplay t)
    (when (and lds-test-input (> lds-draw-count (cdr lds-test-input)))
      (setq lds-test-redraw (* 1000 (- (float-time) (car lds-test-input))) lds-test-input nil))
    (let ((data
           (append
            (list :pid (emacs-pid) :tick (cl-incf lds-test-ticks)
                  :visible (and (eq (frame-visible-p) t)
                                (get-buffer-window (if lds-test-view lds-view (lispm-desktop-buffer)) t) t)
                  :online lds-online :scene lds-scene)
            (if lds-test-view
                (list :navigate lds-test-directory :redraw lds-test-redraw :finder (and (frame-live-p lds-folder-frame) t) :selected lds-last-selection :reason lds-reason :draws lds-draw-count
                      :hash (and lds-image (secure-hash 'sha256 (plist-get (cdr lds-image) :data))))
              (list :opens lds-test-opens
                    :selected (when-let* ((k (buffer-local-value 'lispm-desktop--selected
                                                                  (lispm-desktop-buffer))))
                                (symbol-name k))
                    :intact (with-current-buffer " *unsaved LDS probe*"
                              (and (buffer-modified-p) (equal (buffer-string) "survived"))))))))
      (with-temp-file (concat path ".tmp") (insert (json-serialize data :null-object nil)))
      (rename-file (concat path ".tmp") path t))))
(run-at-time .25 .15 #'lds-test-report)
