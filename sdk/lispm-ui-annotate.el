;;; lispm-ui-annotate.el --- Semantic inline text span annotations -*- lexical-binding: t; -*-

;; Copyright (C) 2026  Ryan.K

;; Author: Ryan.K
;; URL: https://github.com/LispMachineLab/lispm-ui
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

;; Reusable inline text span annotations (diagnostics, proofreading marks,
;; semantic highlights) styled from `lispm-ui-tokens' across GUI and TTY:
;;
;; - `lispm-ui-annotate-put': attach a toned inline overlay to [START, END).
;; - `lispm-ui-annotate-set-group': atomically replace annotations for a group
;;   key (e.g., sentence hash or diagnostic source).
;; - `lispm-ui-annotate-clear' / `lispm-ui-annotate-prune-groups': cleanup.
;; - `lispm-ui-annotate-at' / `lispm-ui-annotate-all': priority-ordered queries
;;   with live synchronized overlay bounds.
;; - `lispm-ui-annotate-replace': safely replace an annotated span in place.

;;; Code:

(require 'cl-lib)
(require 'seq)
(require 'subr-x)
(require 'lispm-ui-base)
(require 'lispm-ui-tokens)

(cl-defstruct (lispm-ui-annotation
               (:constructor lispm-ui-annotation--create)
               (:predicate lispm-ui-annotation-p))
  "A live inline text span annotation backed by an Emacs overlay."
  (start 1 :type integer)
  (end 1 :type integer)
  (tone 'info :type symbol)
  (group nil)
  (priority 10 :type integer)
  (tooltip nil)
  (data nil)
  (overlay nil))

(defun lispm-ui-annotate-tone-face (tone)
  "Return a face plist derived from `lispm-ui-tokens' for semantic TONE.
Supported tones: `danger', `warning', `info', `success', `accent', `neutral'."
  (let* ((spec
          (pcase tone
            ('danger
             (list (or (lispm-ui-token :danger-bg) "#fee2e2")
                   (or (lispm-ui-token :danger-on-bg) "#b91c1c")
                   (or (lispm-ui-token :danger-border) "#ef4444")))
            ('warning
             (list (or (lispm-ui-token :warning-bg) "#fef3c7")
                   (or (lispm-ui-token :warning-on-bg) "#b45309")
                   (or (lispm-ui-token :warning-border) "#f59e0b")))
            ('success
             (list (or (lispm-ui-token :success-bg) "#dcfce7")
                   (or (lispm-ui-token :success-on-bg) "#15803d")
                   (or (lispm-ui-token :success-border) "#22c55e")))
            ('info
             (list (or (lispm-ui-token :info-bg) "#dbeafe")
                   (or (lispm-ui-token :info-on-bg) "#1d4ed8")
                   (or (lispm-ui-token :info-border) "#3b82f6")))
            (_
             (list (or (lispm-ui-token :surface-2) "#e4e4e7")
                   (or (lispm-ui-color :text) "#111111")
                   (or (lispm-ui-token :border-strong) "#a1a1aa")))))
         (bg (nth 0 spec))
         (fg (nth 1 spec))
         (border (nth 2 spec)))
    (if (lispm-ui-tty-p)
        `(:background ,bg :foreground ,fg :underline t)
      `(:background ,bg :foreground ,fg
        :underline (:color ,border :style wave)))))

(defun lispm-ui-annotate--overlay-to-struct (ov)
  "Build a `lispm-ui-annotation' reflecting OV's current live bounds."
  (lispm-ui-annotation--create
   :start (overlay-start ov)
   :end (overlay-end ov)
   :tone (overlay-get ov 'lispm-ui-annotate-tone)
   :group (overlay-get ov 'lispm-ui-annotate-group)
   :priority (or (overlay-get ov 'priority) 10)
   :tooltip (overlay-get ov 'help-echo)
   :data (overlay-get ov 'lispm-ui-annotate-data)
   :overlay ov))

(cl-defun lispm-ui-annotate-put (buffer start end &key (tone 'info) group
                                        (priority 10) tooltip data)
  "Create a semantic inline annotation over [START, END) in BUFFER.
Returns a `lispm-ui-annotation' struct, or nil if range is invalid."
  (when (buffer-live-p buffer)
    (with-current-buffer buffer
      (when (and (integerp start) (integerp end)
                 (>= start (point-min)) (<= end (point-max)) (< start end))
        (let ((ov (make-overlay start end buffer t nil)))
          (overlay-put ov 'lispm-ui-annotate t)
          (overlay-put ov 'lispm-ui-annotate-tone tone)
          (overlay-put ov 'lispm-ui-annotate-group group)
          (overlay-put ov 'lispm-ui-annotate-data data)
          (overlay-put ov 'face (lispm-ui-annotate-tone-face tone))
          (overlay-put ov 'mouse-face 'highlight)
          (overlay-put ov 'priority priority)
          (when (stringp tooltip)
            (overlay-put ov 'help-echo tooltip))
          (lispm-ui-annotate--overlay-to-struct ov))))))

(defun lispm-ui-annotate-clear (buffer &optional group)
  "Remove inline annotations in BUFFER.
When GROUP is non-nil, remove only annotations whose group equals GROUP."
  (when (buffer-live-p buffer)
    (with-current-buffer buffer
      (dolist (ov (overlays-in (point-min) (point-max)))
        (when (and (overlay-get ov 'lispm-ui-annotate)
                   (or (null group)
                       (equal (overlay-get ov 'lispm-ui-annotate-group) group)))
          (delete-overlay ov))))))

(defun lispm-ui-annotate-prune-groups (buffer active-groups)
  "Remove annotations in BUFFER whose non-nil group is absent from ACTIVE-GROUPS."
  (when (buffer-live-p buffer)
    (with-current-buffer buffer
      (dolist (ov (overlays-in (point-min) (point-max)))
        (when (overlay-get ov 'lispm-ui-annotate)
          (let ((g (overlay-get ov 'lispm-ui-annotate-group)))
            (when (and g (not (member g active-groups)))
              (delete-overlay ov))))))))

(defun lispm-ui-annotate-set-group (buffer group specs)
  "Atomically replace annotations for GROUP in BUFFER with SPECS.
Each element of SPECS is a plist with `:start', `:end', `:tone',
`:priority', `:tooltip', and `:data'.  Returns created annotations."
  (when (buffer-live-p buffer)
    (lispm-ui-annotate-clear buffer group)
    (seq-keep
     (lambda (spec)
       (lispm-ui-annotate-put
        buffer
        (plist-get spec :start)
        (plist-get spec :end)
        :tone (or (plist-get spec :tone) 'info)
        :group group
        :priority (or (plist-get spec :priority) 10)
        :tooltip (plist-get spec :tooltip)
        :data (plist-get spec :data)))
     specs)))

(defun lispm-ui-annotate-at (buffer pos)
  "Return the highest-priority `lispm-ui-annotation' at POS in BUFFER, or nil."
  (when (buffer-live-p buffer)
    (with-current-buffer buffer
      (let ((ovs (seq-filter (lambda (ov) (overlay-get ov 'lispm-ui-annotate))
                             (overlays-at pos))))
        (when ovs
          (let ((best (car (seq-sort
                            (lambda (a b)
                              (> (or (overlay-get a 'priority) 0)
                                 (or (overlay-get b 'priority) 0)))
                            ovs))))
            (lispm-ui-annotate--overlay-to-struct best)))))))

(defun lispm-ui-annotate-all (buffer &optional group)
  "Return all live `lispm-ui-annotation' structs in BUFFER sorted by start.
When GROUP is non-nil, filter to annotations belonging to GROUP."
  (when (buffer-live-p buffer)
    (with-current-buffer buffer
      (let ((ovs (seq-filter
                  (lambda (ov)
                    (and (overlay-get ov 'lispm-ui-annotate)
                         (or (null group)
                             (equal (overlay-get ov 'lispm-ui-annotate-group) group))))
                  (overlays-in (point-min) (point-max)))))
        (mapcar #'lispm-ui-annotate--overlay-to-struct
                (seq-sort (lambda (a b) (< (overlay-start a) (overlay-start b))) ovs))))))

(defun lispm-ui-annotate-replace (buffer start end replacement)
  "Replace text in [START, END) of BUFFER with REPLACEMENT and clear annotations."
  (when (and (buffer-live-p buffer)
             (integerp start) (integerp end)
             (stringp replacement))
    (with-current-buffer buffer
      (when (and (>= start (point-min)) (<= end (point-max)) (<= start end))
        (save-excursion
          (dolist (ov (overlays-in start end))
            (when (overlay-get ov 'lispm-ui-annotate)
              (delete-overlay ov)))
          (goto-char start)
          (delete-region start end)
          (insert replacement)
          t)))))

(provide 'lispm-ui-annotate)
;;; lispm-ui-annotate.el ends here
