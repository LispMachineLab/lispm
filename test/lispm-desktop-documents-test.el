;;; lispm-desktop-documents-test.el --- Tests for desktop PDF/Office routing and viewer UI  -*- lexical-binding: t; -*-

;; Copyright (C) 2026  Ryan.K
;; SPDX-License-Identifier: AGPL-3.0-or-later

;;; Commentary:

;; Regression tests for Finder PDF/Office routing, viewer decoration suppression
;; (`image-mode' and `doc-view-mode'), and Platinum scroll bar viewer support.

;;; Code:

(require 'ert)
(require 'cl-lib)
(require 'lispm-desktop-finder)
(require 'lispm-desktop-interface)
(require 'lispm-desktop-platinum-scroll)

(ert-deftest lispm-desktop-documents-test-finder-routing ()
  "Verify Finder routes PDFs, Office documents, and plain files appropriately."
  (let ((events nil)
        (webkit-p t)
        (soffice-p nil))
    (cl-letf (((symbol-function 'lispm-browser-available-p) (lambda () webkit-p))
              ((symbol-function 'lispm-browser-open-file)
               (lambda (f &optional _) (push (list 'webkit f) events)))
              ((symbol-function 'lispm-desktop-needs-ensure)
               (lambda (needs who then)
                 (push (list 'needs who (caar needs) (cadar needs)) events)
                 (funcall then t)))
              ((symbol-function 'lispm-desktop-editor-activate)
               (lambda () (push 'editor events)))
              ((symbol-function 'find-file)
               (lambda (f) (push (list 'find-file f) events)))
              ((symbol-function 'lispm-finder--open-external)
               (lambda (f) (push (list 'external f) events)))
              ((symbol-function 'executable-find)
               (lambda (prog) (and (equal prog "soffice") soffice-p "/usr/bin/soffice"))))
      ;; 1. PDF with `auto' and WebKit available opens in WebKit.
      (let ((lispm-desktop-pdf-viewer 'auto))
        (lispm-desktop-finder--edit "/tmp/paper.pdf"))
      (should (equal (nreverse events) '((webkit "/tmp/paper.pdf"))))
      ;; 2. PDF with `auto' and no WebKit checks `pdftoppm' need and opens in editor.
      (setq events nil webkit-p nil)
      (let ((lispm-desktop-pdf-viewer 'auto))
        (lispm-desktop-finder--edit "/tmp/paper.pdf"))
      (should (equal (nreverse events)
                     '((needs "Emacs" program "pdftoppm")
                       editor
                       (find-file "/tmp/paper.pdf"))))
      ;; 3. PDF with `system' opens externally.
      (setq events nil)
      (let ((lispm-desktop-pdf-viewer 'system))
        (lispm-desktop-finder--edit "/tmp/paper.pdf"))
      (should (equal (nreverse events) '((external "/tmp/paper.pdf"))))
      ;; 4. Office `.docx' without `soffice' opens externally; with `soffice', in editor.
      (setq events nil soffice-p nil)
      (lispm-desktop-finder--edit "/tmp/report.docx")
      (should (equal (nreverse events) '((external "/tmp/report.docx"))))
      (setq events nil soffice-p t)
      (lispm-desktop-finder--edit "/tmp/report.docx")
      (should (equal (nreverse events) '(editor (find-file "/tmp/report.docx")))))))

(ert-deftest lispm-desktop-documents-test-viewer-decorations ()
  "Verify `lispm-desktop-disable-viewer-decorations' disables line numbers and hl-line."
  (require 'hl-line)
  (with-temp-buffer
    (display-line-numbers-mode 1)
    (visual-line-mode 1)
    (hl-line-mode 1)
    (lispm-desktop-disable-viewer-decorations)
    (should-not display-line-numbers-mode)
    (should-not visual-line-mode)
    (should-not global-hl-line-mode)
    (should-not hl-line-mode)))

(ert-deftest lispm-desktop-documents-test-platinum-scroll-doc-view ()
  "Platinum scroll bar computes proportional thumbs and navigates pages in `doc-view-mode'."
  (with-temp-buffer
    (setq major-mode 'doc-view-mode)
    (let ((current-page 2)
          (jumped nil))
      (cl-letf (((symbol-function 'window-buffer) (lambda (_) (current-buffer)))
                ((symbol-function 'image-mode-window-get)
                 (lambda (prop &optional _) (and (eq prop 'page) current-page)))
                ((symbol-function 'doc-view-last-page-number) (lambda () 10))
                ((symbol-function 'doc-view-goto-page) (lambda (p) (setq jumped p)))
                ((symbol-function 'doc-view-next-page) (lambda (&optional _) (setq jumped 'next)))
                ((symbol-function 'doc-view-previous-page) (lambda (&optional _) (setq jumped 'prev))))
        (let ((thumb (lispm-desktop-platinum--window-thumb (selected-window) 200)))
          (should (consp thumb))
          (should (> (car thumb) 0)))
        (funcall (lispm-desktop-platinum--scroll-step-fn (selected-window) t 'page))
        (should (eq jumped 'next))
        (funcall (lispm-desktop-platinum--scroll-step-fn (selected-window) nil 'page))
        (should (eq jumped 'prev))
        (lispm-desktop-platinum--scroll-to-fraction (selected-window) 0.0)
        (should (= jumped 1))
        (lispm-desktop-platinum--scroll-to-fraction (selected-window) 0.5)
        (should (= jumped 5))
        (lispm-desktop-platinum--scroll-to-fraction (selected-window) 1.0)
        (should (= jumped 10))))))

(provide 'lispm-desktop-documents-test)
;;; lispm-desktop-documents-test.el ends here
