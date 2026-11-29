;;; lispm-desktop-update-clean.el --- Agent-assisted cleanup of dirty LispM checkouts  -*- lexical-binding: t; -*-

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

;; When Software Update finds newer releases that cannot be installed
;; because a LispM checkout has uncommitted edits, untracked target
;; collisions, or local commits, `lispm-desktop-update-clean-with-agent'
;; opens an agent session in the affected checkout root and submits a
;; structured task to inspect, preserve any unique work, clean the working
;; tree, and re-run Software Update.

;;; Code:

(require 'cl-lib)
(require 'seq)
(require 'subr-x)
(require 'lispm-desktop-i18n)
(require 'lispm-desktop-store-installer)

(defvar lispm-desktop-apps)

(declare-function lispm-desktop-update-kept-releases "lispm-desktop-update" ())
(declare-function lispm-desktop-update-title "lispm-desktop-update" (update))
(declare-function lispm-ui-alert "lispm-ui-ask" (icon message buttons &optional detail))
(declare-function lispm-ui-popup-available-p "lispm-ui-popup" ())
(declare-function lispm-desktop-assistant--focus-mode-p "lispm-desktop-assistant" ())
(declare-function lispm-desktop-assistant--tty-alert "lispm-desktop-assistant" (icon message buttons &optional detail))
(declare-function lispm-desktop-apps-activate "lispm-desktop-apps" (app))
(declare-function lispm-desktop-sidebar-current-view "lispm-desktop-sidebar" ())
(declare-function lispm-desktop-sidebar-select "lispm-desktop-sidebar" (view))
(declare-function lispm-desktop-settings--shown-p "lispm-desktop-settings" (panel))
(declare-function lispm-desktop-app-window-close "lispm-desktop-app-window" (id))
(declare-function lispm-terminal-p "lispm-terminal" ())
(declare-function lispm-agents-available "lispm-agents" ())
(declare-function lispm-agents-new "lispm-agents" (agent &optional directory))
(declare-function lispm-agents-show "lispm-agents-terminals" (buffer))
(declare-function lispm-agents-of-buffer "lispm-agents" (buffer))
(declare-function lispm-agents-props "lispm-agents" (agent))
(declare-function lispm-agents-submit-to-buffer "lispm-agents-actions" (target text))
(declare-function lispm-agents-terminal-submit "lispm-agents-terminals" (terminal text))
(declare-function lispm-desktop-lispm-new "lispm-desktop-lispm" (directory &optional role))
(declare-function lispm-desktop-lispm-submit "lispm-desktop-lispm" (buffer text))

;;;; Pure Formatting & Directory Selection

(defun lispm-desktop-update--kept-summary (kept)
  "Return a single-line summary of KEPT checkouts and why each was skipped."
  (mapconcat (lambda (result)
               (let ((reason (plist-get result :reason)))
                 (if (stringp reason)
                     (format "%s (%s)"
                             (lispm-desktop-update-title result)
                             (lispm-desktop-tr reason))
                   (lispm-desktop-update-title result))))
             kept "; "))

(defun lispm-desktop-update--short-rev (rev)
  "Return up to seven characters of commit hash REV, or \"?\" when missing."
  (if (and (stringp rev) (not (string-empty-p rev)))
      (substring rev 0 (min 7 (length rev)))
    "?"))

(defun lispm-desktop-update--tree-collision-p (tree-output untracked ignore-case)
  "Return non-nil when any path in UNTRACKED collides with TREE-OUTPUT."
  (let ((paths (and tree-output (split-string tree-output "\n" t))))
    (seq-some (lambda (local)
                (lispm-desktop-store--path-collision paths local ignore-case))
              untracked)))

(defun lispm-desktop-update--clean-directory (checkouts)
  "Return the workspace directory for cleaning CHECKOUTS with an agent."
  (let ((dirs (delete-dups
               (seq-keep (lambda (result)
                           (when-let* ((dir (plist-get result :directory)))
                             (file-name-as-directory (expand-file-name dir))))
                         checkouts))))
    (cond
     ((null dirs) default-directory)
     ((null (cdr dirs)) (car dirs))
     (t
      (let* ((parents (delete-dups
                       (mapcar (lambda (dir)
                                 (file-name-directory (directory-file-name dir)))
                               dirs)))
             (parent (car parents)))
        (if (and (null (cdr parents))
                 (stringp parent)
                 (not (equal parent "/")))
            (file-name-as-directory parent)
          (car dirs)))))))

(defun lispm-desktop-update--clean-prompt (checkouts)
  "Compose the agent task prompt for inspecting and cleaning CHECKOUTS."
  (concat
   (lispm-desktop-tr
    "Software Update cannot update the following LispM checkouts because of local changes:")
   "\n\n"
   (mapconcat
    (lambda (result)
      (let ((name (or (plist-get result :name) "LispM"))
            (dir (abbreviate-file-name (plist-get result :directory)))
            (from (lispm-desktop-update--short-rev (plist-get result :from)))
            (release (or (plist-get result :release) "?"))
            (to (lispm-desktop-update--short-rev (plist-get result :to)))
            (reason (plist-get result :reason)))
        (format "- %s (%s): HEAD %s -> %s (%s)%s"
                name dir from release to
                (if (stringp reason)
                    (format " — %s" (lispm-desktop-tr reason))
                  ""))))
    checkouts "\n")
   "\n\n"
   (lispm-desktop-tr
    "Please inspect `git status` and `git diff` against the target release in each repository above, back up or stash any unique local work worth keeping, clean tracked changes and any untracked files that collide with the target release (leaving unrelated runtime files such as `elpa/`, `.cache/`, or `*.eld` intact), and then run `(lispm-desktop-update-now)` so Software Update can proceed.")
   "\n"))

;;;; Host Workspace & Agent Dispatch

(defun lispm-desktop-update--prepare-clean-workspace ()
  "Close the floating Software Update panel and bring the Agent workspace front."
  (when (and (fboundp 'lispm-desktop-settings--shown-p)
             (lispm-desktop-settings--shown-p 'update)
             (fboundp 'lispm-desktop-app-window-close))
    (lispm-desktop-app-window-close 'system))
  (unless (and (fboundp 'lispm-terminal-p) (lispm-terminal-p))
    (when (and (fboundp 'lispm-desktop-apps-activate)
               (assq 'editor (bound-and-true-p lispm-desktop-apps)))
      (lispm-desktop-apps-activate 'editor))
    (when (and (fboundp 'lispm-desktop-sidebar-current-view)
               (fboundp 'lispm-desktop-sidebar-select)
               (memq (lispm-desktop-sidebar-current-view) '(files shells)))
      (lispm-desktop-sidebar-select 'agents))))

(defun lispm-desktop-update--open-clean-agent (directory)
  "Start and display an agent session in DIRECTORY; return its buffer."
  (let* ((available (and (fboundp 'lispm-agents-available)
                         (lispm-agents-available)))
         (agent (or (car (assq 'lispm available))
                    (caar available))))
    (cond
     ((and agent (fboundp 'lispm-agents-new))
      (lispm-agents-new agent directory))
     ((fboundp 'lispm-desktop-lispm-new)
      (let ((buffer (lispm-desktop-lispm-new directory)))
        (if (fboundp 'lispm-agents-show)
            (lispm-agents-show buffer)
          (pop-to-buffer buffer))
        buffer))
     (t
      (user-error (lispm-desktop-tr "No agent is available to clean local changes"))))))

(defun lispm-desktop-update--submit-clean-prompt (buffer prompt)
  "Submit cleanup task PROMPT immediately to agent BUFFER."
  (cond
   ((fboundp 'lispm-agents-submit-to-buffer)
    (lispm-agents-submit-to-buffer buffer prompt))
   ((and (fboundp 'lispm-agents-of-buffer)
         (fboundp 'lispm-agents-props)
         (when-let* ((props (lispm-agents-props (lispm-agents-of-buffer buffer)))
                     (fn (or (plist-get props :submit)
                             (plist-get props :deliver)
                             (plist-get props :send))))
           (funcall fn buffer prompt)
           t)))
   ((fboundp 'lispm-desktop-lispm-submit)
    (lispm-desktop-lispm-submit buffer prompt))
   ((fboundp 'lispm-agents-terminal-submit)
    (lispm-agents-terminal-submit buffer prompt))
   (t
    (user-error (lispm-desktop-tr "No agent is available to clean local changes")))))

(defun lispm-desktop-update-clean-with-agent (&optional checkouts)
  "Start an agent task to inspect and clean dirty LispM CHECKOUTS before update.
CHECKOUTS defaults to `lispm-desktop-update-kept-releases'."
  (interactive)
  (let ((blocked (or checkouts (lispm-desktop-update-kept-releases))))
    (unless blocked
      (user-error (lispm-desktop-tr "No checkout with local changes blocks updating")))
    (let ((directory (lispm-desktop-update--clean-directory blocked))
          (prompt (lispm-desktop-update--clean-prompt blocked)))
      (lispm-desktop-update--prepare-clean-workspace)
      (let ((buffer (lispm-desktop-update--open-clean-agent directory)))
        (lispm-desktop-update--submit-clean-prompt buffer prompt)
        buffer))))

(defun lispm-desktop-update--alert (icon title buttons detail)
  "Present an update alert with ICON, TITLE, BUTTONS and DETAIL."
  (if (and (not (lispm-ui-popup-available-p))
           (not (display-graphic-p))
           (fboundp 'lispm-desktop-assistant--tty-alert))
      (lispm-desktop-assistant--tty-alert icon title buttons detail)
    (lispm-ui-alert icon title buttons detail)))

(defun lispm-desktop-update--offer-kept (kept)
  "Warn that KEPT checkouts have local changes and offer Clean."
  (let ((summary (lispm-desktop-update--kept-summary kept)))
    (with-local-quit
      (cond
       ((and (fboundp 'lispm-desktop-assistant--focus-mode-p)
             (lispm-desktop-assistant--focus-mode-p))
        (if (active-minibuffer-window)
            (message (lispm-desktop-tr
                      "Software Update: local changes prevent updating (%s); clean them first (M-x lispm-desktop-update-clean-with-agent).")
                     summary)
          (when (let ((use-dialog-box nil))
                  (y-or-n-p
                   (lispm-desktop-tr
                    "Local changes prevent updating (%s).  Start an agent task to clean them? "
                    summary)))
            (lispm-desktop-update-clean-with-agent kept))))
       ((or (active-minibuffer-window)
            (not (fboundp 'lispm-ui-popup-available-p)))
        (message (lispm-desktop-tr
                  "Software Update: local changes prevent updating (%s); clean them first (M-x lispm-desktop-update-clean-with-agent).")
                 summary))
       (t
        (let ((title (lispm-desktop-tr
                      "Local changes prevent updating; clean them before updating."))
              (buttons `((,(lispm-desktop-tr "Later") later cancel)
                         (,(lispm-desktop-tr "Clean…") clean default)))
              (detail (lispm-desktop-tr
                       "%s.  Clean starts an agent task to inspect and clean local changes before updating."
                       summary)))
          (when (eq 'clean (lispm-desktop-update--alert 'caution title buttons detail))
            (lispm-desktop-update-clean-with-agent kept))))))))

(provide 'lispm-desktop-update-clean)
;;; lispm-desktop-update-clean.el ends here
