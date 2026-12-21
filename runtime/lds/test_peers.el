;;; test_peers.el --- Batch checks at the two Lisp endpoints -*- lexical-binding: t; -*-
;; SPDX-License-Identifier: AGPL-3.0-or-later
(require 'ert)
(require 'lispm-desktop)
(setenv "LISPM_LDS_ENDPOINT" "unused")
(load (expand-file-name "editor.el" (file-name-directory load-file-name)) nil t)
(cancel-timer lds-timer)
(load (expand-file-name "viewer.el" (file-name-directory load-file-name)) nil t)
(cancel-timer lds-timer)

(ert-deftest lds-view-bindings-and-bound ()
  (with-current-buffer lds-view
    (let ((lds-panes (list (make-lds-pane :scene "fixture" :buffer lds-view))) (lds-input-queue nil))
      (dolist (key '([down] [up] [return]))
        (call-interactively (lookup-key (current-local-map) key)))
      (should (equal (mapcar (lambda (x) (nth 2 x)) lds-input-queue)
                     '("down" "up" "open")))
      (dotimes (_ 40) (lds-input "next"))
      (should (= 16 (length lds-input-queue))))))

(ert-deftest lds-fragmented-recovery ()
  (let ((lds-process (make-pipe-process :name "test" :noquery t))
        (lds-scene "old") (lds-rev 8) (lds-busy (float-time))
        (lds-on-reply #'lds-view-receive))
    (unwind-protect
        (progn
          (lds-filter lds-process "{\"scene\":\"new\",")
          (should lds-busy)
          (lds-filter lds-process "\"sequence\":1,\"online\":false,\"reason\":\"stale\"}\n")
          (should (equal lds-scene "new"))
          (should (and (zerop lds-rev) (not lds-online) (not lds-busy))))
      (delete-process lds-process))))

(ert-deftest lds-commit-once-and-expire ()
  (lispm-desktop-set-look 'platinum)
  (set-window-buffer (selected-window) (lispm-desktop-buffer))
  (with-current-buffer (lispm-desktop-buffer)
    (lispm-desktop--select nil)
    (let* ((win (selected-window))
           (lds-current (make-lds-slot :id "w1" :window win :buffer (current-buffer)
                                       :stamp (lds-window-stamp win)))
           (lds-slots (list lds-current))
           (row (list :surface "w1" :scene "fixture" :sequence 1 :selected "home" :command "home"))
           (opens 0))
      (cl-letf (((symbol-function 'lispm-desktop-open) (lambda () (cl-incf opens))))
        (lds-windows-receive row 1.5)
        (sleep-for .05)
        (should (eq lispm-desktop--selected 'home))
        (should (zerop opens))
        ;; Batch redisplay may allocate a mode line after the first draw.
        (setf (lds-slot-stamp lds-current) (lds-window-stamp win))
        (plist-put row :sequence 2)
        (lds-windows-receive row .01)
        (lds-windows-receive row .01)
        (sleep-for .05)
        (should (= 1 opens))))))

(ert-deftest lds-finder-export ()
  (require 'lispm-finder)
  (with-temp-buffer
    (lispm-finder-mode)
    (setq-local lispm-finder--columns 2 lispm-finder--directory temporary-file-directory
                lispm-finder--items '(("A" . t) ("B" . t) ("C" . t)))
    (let ((drawing (lds-folder 500 400)))
      (should (= 3 (length (plist-get drawing :icons))))
      (should (equal "C" (aref (aref (plist-get drawing :steps) 1) 2)))
      (should (json-serialize drawing :null-object nil)))))

(ert-deftest lds-finder-checkpoint-local-only ()
  (require 'lispm-finder)
  (let ((lds-folder-frame (selected-frame))
        (lds-folder-state (make-temp-file "finder-state"))
        (lds-last-folder nil))
    (unwind-protect
        (with-temp-buffer
          (lispm-finder-mode)
          (setq-local lispm-finder--directory "/tmp/"
                      lispm-finder--back (make-list 80 "/tmp/")
                      lispm-finder--selected "test")
          (lds-folder-save)
          (let ((state (json-parse-string lds-last-folder :object-type 'plist)))
            (should (= 64 (length (plist-get state :back))))
            (should (equal "test" (plist-get state :selected)))))
      (delete-file lds-folder-state))))
