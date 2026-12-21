;;; early-init.el --- Application runtime before NS frame creation -*- lexical-binding: t; -*-
;; SPDX-License-Identifier: AGPL-3.0-or-later
(setq package-enable-at-startup nil
      inhibit-startup-screen t
      inhibit-startup-message t
      initial-scratch-message nil)
;; Only the initial control frame. AppKit frames inherit normal visibility.
(setf (alist-get 'visibility initial-frame-alist) nil)
(add-to-list 'display-buffer-alist
             '("\\*Warnings\\*" (display-buffer-no-window) (allow-no-window . t)))
