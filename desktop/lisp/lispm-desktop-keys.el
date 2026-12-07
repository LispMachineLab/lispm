;;; lispm-desktop-keys.el --- Global keys and the Evil leader  -*- lexical-binding: t; -*-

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

;; Global keys, and the leader key (SPC) of the vim editing style.

;;; Code:

(require 'lispm-desktop-core)

(declare-function evil-set-leader "evil-core" (state key &optional localleader))
(declare-function evil-define-key "evil-core" (state keymap key def &rest bindings))

(defconst lispm-desktop-leader-bindings
  '(("e" . find-file)
    ("b" . consult-buffer)
    ("k" . kill-buffer)
    ("d" . dired)
    ("z" . repeat)
    ("n" . next-buffer)
    ("p" . previous-buffer)
    ("0" . delete-window)
    ("1" . delete-other-windows)
    ("2" . split-window-below)
    ("3" . split-window-right)
    ("4" . other-window)
    ("w" . lispm-desktop-workspaces-switch)
    ("5" . other-frame)
    ("g" . magit-status)
    ("t" . lispm-desktop-eat-new)
    ("ff" . consult-find)
    ("fr" . consult-ripgrep)
    ("T" . treemacs-add-and-display-current-project)
    ("xb" . lispm-browser-browse-url)
    ("xs" . lispm-browser-web-search)
    ("xu" . lispm-browser-open-url-at-point))
  "Key suffixes bound under the evil leader key, paired with their commands.")

(defvar lispm-desktop-leader-map
  (let ((map (make-sparse-keymap)))
    (pcase-dolist (`(,suffix . ,command) lispm-desktop-leader-bindings)
      (define-key map (kbd suffix) command))
    map)
  "Prefix keymap populated from `lispm-desktop-leader-bindings'.")

(defun lispm-desktop-setup-keymapping ()
  "Set up basic keybindings."
  (with-eval-after-load 'evil
    (evil-set-leader '(normal visual motion) (kbd "SPC"))
    (dolist (binding lispm-desktop-leader-bindings)
      (evil-define-key '(normal visual motion) 'global
        (kbd (concat "<leader>" (car binding))) (cdr binding)))
    (evil-define-key '(normal visual motion emacs insert) 'global
      (kbd "M-SPC") lispm-desktop-leader-map))
  (defalias 'yes-or-no-p 'y-or-n-p)
  (global-set-key (kbd "C-<tab>") 'other-window)
  (global-set-key (kbd "C-x C-b") 'consult-buffer)
  (when (eq (lookup-key global-map (kbd "C-x RET")) #'toggle-frame-fullscreen)
    (define-key global-map (kbd "C-x RET") mule-keymap))
  (global-set-key (kbd "<f11>") #'toggle-frame-fullscreen)
  (global-set-key (kbd "C-c F") #'toggle-frame-fullscreen)
  (lispm-desktop-bind-global-clipboard-keys global-map)
  (lispm-desktop-setup-meta-key-issue))


(provide 'lispm-desktop-keys)
;;; lispm-desktop-keys.el ends here
