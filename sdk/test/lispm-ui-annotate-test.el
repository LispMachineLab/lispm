;;; lispm-ui-annotate-test.el --- Tests for lispm-ui-annotate & top split -*- lexical-binding: t; -*-

;; Copyright (C) 2026  Ryan.K
;; SPDX-License-Identifier: AGPL-3.0-or-later

;;; Commentary:

;; ERT tests for `lispm-ui-annotate' and `lispm-ui-split' top pane support.

;;; Code:

(require 'ert)
(require 'lispm-ui-annotate)
(require 'lispm-ui-layout)

(ert-deftest lispm-ui-annotate-put-query-and-priority ()
  (with-temp-buffer
    (insert "He go to recieve it.")
    (let ((buf (current-buffer)))
      (lispm-ui-annotate-put buf 1 6 :tone 'warning :group "s1" :priority 10
                             :tooltip "syntax" :data 'syntax-item)
      (lispm-ui-annotate-put buf 4 6 :tone 'danger :group "s1" :priority 20
                             :tooltip "word" :data 'word-item)
      (let ((at-4 (lispm-ui-annotate-at buf 4)))
        (should (lispm-ui-annotation-p at-4))
        (should (eq 'danger (lispm-ui-annotation-tone at-4)))
        (should (eq 'word-item (lispm-ui-annotation-data at-4))))
      (should (= 2 (length (lispm-ui-annotate-all buf))))
      (lispm-ui-annotate-prune-groups buf '("other"))
      (should (= 0 (length (lispm-ui-annotate-all buf)))))))

(ert-deftest lispm-ui-annotate-set-group-and-replace ()
  (with-temp-buffer
    (insert "recieve now")
    (let ((buf (current-buffer)))
      (lispm-ui-annotate-set-group
       buf "g1"
       (list (list :start 1 :end 8 :tone 'danger :priority 20 :data 'fix)))
      (should (= 1 (length (lispm-ui-annotate-all buf "g1"))))
      (should (lispm-ui-annotate-replace buf 1 8 "receive"))
      (should (equal "receive now" (buffer-string)))
      (should (= 0 (length (lispm-ui-annotate-all buf)))))))

(ert-deftest lispm-ui-split-supports-top-and-right-panes ()
  (let* ((main-buf (generate-new-buffer " *split-main*"))
         (top-buf (generate-new-buffer " *split-top*"))
         (right-buf (generate-new-buffer " *split-right*"))
         (split nil))
    (unwind-protect
        (progn
          (delete-other-windows)
          (set-window-buffer (selected-window) main-buf)
          (setq split (lispm-ui-split-create :main-window (selected-window)
                                             :right-width 36 :top-height 8))
          (let ((rwin (lispm-ui-split-open split 'right right-buf))
                (twin (lispm-ui-split-open split 'top top-buf)))
            (should (window-live-p rwin))
            (should (window-live-p twin))
            (should (lispm-ui-split-pane-visible-p split 'right))
            (should (lispm-ui-split-pane-visible-p split 'top))
            (should (eq top-buf (window-buffer (lispm-ui-split-pane-window split 'top))))
            (should (eq right-buf (window-buffer (lispm-ui-split-pane-window split 'right)))))
          (lispm-ui-split-dispose split)
          (should-not (lispm-ui-split-pane-visible-p split 'top))
          (should-not (lispm-ui-split-pane-visible-p split 'right)))
      (when split (lispm-ui-split-dispose split))
      (dolist (b (list main-buf top-buf right-buf))
        (when (buffer-live-p b) (kill-buffer b))))))

(provide 'lispm-ui-annotate-test)
;;; lispm-ui-annotate-test.el ends here
