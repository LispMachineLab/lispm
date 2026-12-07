;;; lispm-desktop-early.el --- Settings made before the first frame  -*- lexical-binding: t; -*-

;; Copyright (C) 2026  Ryan.K

;; Author: Ryan.K
;; URL: https://github.com/LispMachineLab/lispm-desktop
;; SPDX-License-Identifier: AGPL-3.0-or-later

;; This file is not part of GNU Emacs.

;; This program is free software; you can redistribute it and/or modify
;; it under the terms of the GNU Affero General Public License as published
;; by the Free Software Foundation, either version 3 of the License, or
;; (at your option) any later version.

;; This program is distributed in the hope that it will be useful,
;; but WITHOUT ANY WARRANTY; without even the implied warranty of
;; MERCHANTABILITY or FITNESS FOR A PARTICULAR PURPOSE.  See the
;; GNU Affero General Public License for more details.

;; You should have received a copy of the GNU Affero General Public License
;; along with this program.  If not, see <https://www.gnu.org/licenses/>.

;;; Commentary:

;; Loaded from early-init.el: it runs before the first frame is drawn and
;; before packages are initialized.

;;; Code:

;; Terminal emulation (Eat) and language servers allocate heavily while
;; streaming output; at the default 800KB threshold a full-screen agent
;; redraw triggers a collection every fraction of a second.  Collect rarely
;; while busy and catch up when idle instead, but only once a quarter of
;; the threshold was allocated: a full collection of a large heap takes
;; about 0.1 s, which a key pressed meanwhile would wait for.
(setq gc-cons-threshold (* 64 1024 1024)
      read-process-output-max (* 1024 1024))
(run-with-idle-timer 5 t #'garbage-collect-maybe 4)

(setq frame-title-format nil
      icon-title-format nil
      inhibit-startup-screen t
      inhibit-startup-echo-area-message user-login-name
      initial-scratch-message nil
      package-archives
      '(("gnu" . "https://elpa.gnu.org/packages/")
        ("nongnu" . "https://elpa.nongnu.org/nongnu/")
        ("melpa" . "https://melpa.org/packages/")))

(when (eq system-type 'darwin)
  (setq ns-use-proxy-icon nil
        ns-use-native-fullscreen nil))

(defvar native-comp-async-report-warnings-errors)
(defvar native-comp-async-jobs-number)

;; Log asynchronous native-compilation warnings from third-party packages to
;; *Warnings* without popping up its window, and cap background compilation
;; at two concurrent jobs so a full package rebuild cannot saturate the machine.
(setq native-comp-async-report-warnings-errors 'silent
      native-comp-async-jobs-number 2)

;; Native compilation mended for LispM.app's Emacs, before anything is
;; compiled; and `.dir-locals.el' `auto-mode-alist' mended against
;; CVE-2026-131959 before any file is visited; lisp/ is not on the load
;; path yet.
(declare-function lispm-desktop-native-comp-mend "lispm-desktop-native-comp" ())
(declare-function lispm-desktop-dir-locals-mend "lispm-desktop-dir-locals" ())
(let ((here (file-name-directory load-file-name)))
  (load (expand-file-name "lispm-desktop-native-comp" here) nil t)
  (lispm-desktop-native-comp-mend)
  (load (expand-file-name "lispm-desktop-dir-locals" here) nil t)
  (lispm-desktop-dir-locals-mend))

;; Frames stay fully opaque: on macOS any transparency makes every redraw
;; composite the whole window, which made scrolling a terminal stutter.
(dolist (frame-setting '((height . 40)
                         (width . 160)
                         (tool-bar-lines . 0)
                         (vertical-scroll-bars . nil)))
  (add-to-list 'default-frame-alist frame-setting)
  (add-to-list 'initial-frame-alist frame-setting))


(defvar lispm-desktop-early--startup-hidden nil
  "Non-nil when `lispm-desktop-early' hid the initial frame during startup.
Kept distinct from `--lispm-hidden' so standalone hidden sessions are
never revealed unintentionally.")

(defun lispm-desktop-early-reveal-frame ()
  "Reveal the initial graphical frame once the desktop surface is ready."
  (when lispm-desktop-early--startup-hidden
    (setq lispm-desktop-early--startup-hidden nil)
    (let ((frame (selected-frame)))
      (when (and (frame-live-p frame) (display-graphic-p frame))
        (make-frame-visible frame)
        (select-frame-set-input-focus frame)))))

;; Started for an application opened on its own, LispM keeps its desktop
;; out of sight, see lispm-desktop-standalone.el: the first frame, the
;; desktop's, is made unseen.  On a normal graphical start, keep the
;; initial frame hidden while init.el loads so Emacs never flashes
;; *scratch* before `lispm-desktop-activate' paints the desktop, then
;; reveal it at the end of `window-setup-hook'.
(cond
 ((and (eq initial-window-system 'ns) (member "--lispm-hidden" command-line-args))
  (add-to-list 'initial-frame-alist '(visibility . nil)))
 ((and initial-window-system (not noninteractive))
  (setq lispm-desktop-early--startup-hidden t)
  (add-to-list 'initial-frame-alist '(visibility . nil))
  (add-hook 'window-setup-hook #'lispm-desktop-early-reveal-frame 98)))

(provide 'lispm-desktop-early)
;;; lispm-desktop-early.el ends here
