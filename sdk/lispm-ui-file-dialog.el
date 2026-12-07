;;; lispm-ui-file-dialog.el --- Choosing a file, in LispM UI's own dialog  -*- lexical-binding: t; -*-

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

;; Where an application asks for a file, as a form asks for a
;; character's picture (`lispm-ui-choose-file'), LispM UI shows a dialog
;; of its own, as Mac OS 9's Navigation Services showed one: a movable modal window over the window asking,
;; titled with what is asked.  At its top, a pop-up menu of the folder
;; shown and the folders holding it, and buttons popping up the usual
;; places and the files chosen lately; under them the folder's folders
;; and the files that may be chosen, in a list sorted by name or by date,
;; a scroll bar beside it; beside the list, a preview of the picture
;; selected; at the bottom, Cancel, and the default button, which opens
;; the folder selected or chooses the file.
;;
;;   folder --items, sorted--> list --selected--> preview --Choose--> file
;;
;; It is drawn as one image in a child frame and reads events in a loop
;; of its own until a file is chosen or it is cancelled, as LispM UI's
;; alerts do (lispm-ui-modal.el): it waits for the answer as
;; `read-file-name' does, and never hands the choice to the system's own
;; panel, which an application shown on its own would hide.
;;
;; Keys, all on the HHKB: C-n and C-p, or the arrows, select; C-v and
;; M-v go a list's height down and up, M-< and M-> to the ends; Return
;; opens the folder selected or chooses the file, C-f opens a folder too;
;; C-b or Delete goes up to the folder holding this one, ~ home; / pops
;; up the usual places; typing a name's first letters selects it; Escape
;; or C-g cancels.  The mouse selects, opens with a double click, scrolls
;; with the wheel and the scroll bar, and sorts by the column whose
;; heading it presses.  Where no dialog can be drawn, as on a text
;; terminal, the file is read in the minibuffer.

;;; Code:

(require 'cl-lib)
(require 'seq)
(require 'subr-x)
(require 'svg)
(require 'lispm-ui-base)
(require 'lispm-ui-i18n)
(require 'lispm-ui-palette)
(require 'lispm-ui-text)
(require 'lispm-ui-draw)
(require 'lispm-ui-controls)
(require 'lispm-ui-list)
(require 'lispm-ui-scroll)
(require 'lispm-ui-window)
(require 'lispm-ui-icons)
(require 'lispm-ui-popup)
(require 'lispm-ui-alert)
(require 'lispm-ui-menu)
(require 'lispm-ui-modal)
(require 'lispm-ui-ask)

(defconst lispm-ui-file-dialog-width 450
  "Width in pixels of the dialog choosing a file, its outline included.")

(defconst lispm-ui-file-dialog-rows 7
  "How many rows of the dialog's list show at once.")

(defconst lispm-ui-file-dialog-row-height 20
  "Height in pixels of a row of the dialog's list, the white line under it
included, as Mac OS 9's lists drew them.")

(defconst lispm-ui-file-dialog-preview-limit (* 16 1024 1024)
  "Size in bytes of the largest picture the dialog previews.")

(defvar lispm-ui-choose-recent nil
  "The files chosen in the dialog choosing a file, the last first.
`savehist-mode' keeps them from one session to the next.")

(defconst lispm-ui-choose-recent-count 10
  "How many files the dialog's Recent menu keeps.")

(with-eval-after-load 'savehist
  (defvar savehist-additional-variables)
  (add-to-list 'savehist-additional-variables 'lispm-ui-choose-recent))

(cl-defstruct (lispm-ui-file-dialog--dialog
               (:constructor lispm-ui-file-dialog--make-dialog)
               (:copier nil))
  "A dialog choosing a file, as it stands.
ITEMS are the folder's, each (NAME FILE FOLDER TIME), in the order
shown; SELECTED is the index of the one selected, TOP of the first
row shown; SORT is `name' or `date', DESCENDING turns its order over;
PRESSED names the control held down; TYPED and TYPED-AT are the
letters typed to select a name and when the last was; PICTURES keeps
the pictures previewed."
  title predicate preview directory items selected (top 0) (sort 'name) descending
  pressed (typed "") (typed-at 0) (pictures (make-hash-table :test #'equal)))

;;;; The folder's items

(defun lispm-ui-file-dialog--read (directory predicate)
  "Return the items of DIRECTORY the dialog lists, as (NAME FILE FOLDER TIME):
its folders and the files PREDICATE, a function of a file's name, takes,
or all of them for nil; those whose names start with a dot are hidden,
as Finder hid them."
  (let ((items nil))
    (dolist (entry (ignore-errors (directory-files-and-attributes directory nil "\\`[^.]" t)))
      (let* ((file (expand-file-name (concat "./" (car entry)) directory))
             (folder (file-directory-p file)))
        (when (or folder (null predicate) (funcall predicate file))
          (push (list (car entry) file folder (file-attribute-modification-time (cdr entry)))
                items))))
    items))

(defun lispm-ui-file-dialog--item (dialog)
  "Return DIALOG's item selected, or nil."
  (when-let* ((index (lispm-ui-file-dialog--dialog-selected dialog)))
    (nth index (lispm-ui-file-dialog--dialog-items dialog))))

(defun lispm-ui-file-dialog--select (dialog index)
  "Select DIALOG's item INDEX, kept among its items, or none for nil,
scrolled into view."
  (let ((count (length (lispm-ui-file-dialog--dialog-items dialog))))
    (setf (lispm-ui-file-dialog--dialog-selected dialog)
          (and index (> count 0) (max 0 (min index (1- count)))))
    (when-let* ((selected (lispm-ui-file-dialog--dialog-selected dialog)))
      (let ((top (lispm-ui-file-dialog--dialog-top dialog)))
        (cond ((< selected top) (setq top selected))
              ((>= selected (+ top lispm-ui-file-dialog-rows))
               (setq top (- selected lispm-ui-file-dialog-rows -1))))
        (lispm-ui-file-dialog--scroll-to dialog top)))))

(defun lispm-ui-file-dialog--scroll-to (dialog top)
  "Show DIALOG's list from row TOP, kept within its items."
  (setf (lispm-ui-file-dialog--dialog-top dialog)
        (max 0 (min top (- (length (lispm-ui-file-dialog--dialog-items dialog))
                           lispm-ui-file-dialog-rows)))))

(defun lispm-ui-file-dialog--sort (dialog)
  "Sort DIALOG's items as it says, the item selected staying selected:
by name, A first whatever its case, the numbers in names counted, or
by date, the latest first; DESCENDING the other way."
  (let* ((selected (lispm-ui-file-dialog--item dialog))
         (items (sort (copy-sequence (lispm-ui-file-dialog--dialog-items dialog))
                      (if (eq (lispm-ui-file-dialog--dialog-sort dialog) 'date)
                          (lambda (a b) (time-less-p (nth 3 b) (nth 3 a)))
                        (lambda (a b) (string-version-lessp (downcase (car a)) (downcase (car b))))))))
    (setf (lispm-ui-file-dialog--dialog-items dialog)
          (if (lispm-ui-file-dialog--dialog-descending dialog) (nreverse items) items))
    (lispm-ui-file-dialog--select dialog (and selected (seq-position (lispm-ui-file-dialog--dialog-items dialog)
                                                                     selected #'eq)))))

(defun lispm-ui-file-dialog--go (dialog directory &optional name)
  "Show DIRECTORY in DIALOG, the item NAME selected, else the first."
  (let ((directory (file-name-as-directory (expand-file-name directory))))
    (setf (lispm-ui-file-dialog--dialog-directory dialog) directory
          (lispm-ui-file-dialog--dialog-items dialog)
          (lispm-ui-file-dialog--read directory (lispm-ui-file-dialog--dialog-predicate dialog))
          (lispm-ui-file-dialog--dialog-selected dialog) nil
          (lispm-ui-file-dialog--dialog-top dialog) 0)
    (lispm-ui-file-dialog--sort dialog)
    (lispm-ui-file-dialog--select
     dialog (or (and name (seq-position (lispm-ui-file-dialog--dialog-items dialog) name
                                        (lambda (item n) (equal (car item) n))))
                0))))

(defun lispm-ui-file-dialog--parent (directory)
  "Return the folder holding DIRECTORY, or nil at the top."
  (let ((parent (file-name-directory (directory-file-name directory))))
    (unless (or (null parent) (equal parent directory)) parent)))

(defun lispm-ui-file-dialog--up (dialog)
  "Go up to the folder holding the one DIALOG shows, this one selected."
  (let ((directory (lispm-ui-file-dialog--dialog-directory dialog)))
    (when-let* ((parent (lispm-ui-file-dialog--parent directory)))
      (lispm-ui-file-dialog--go dialog parent (file-name-nondirectory (directory-file-name directory))))))

(defun lispm-ui-file-dialog--open (dialog)
  "Open DIALOG's item selected: go into a folder; return a file, chosen."
  (when-let* ((item (lispm-ui-file-dialog--item dialog)))
    (if (nth 2 item)
        (progn (lispm-ui-file-dialog--go dialog (nth 1 item)) nil)
      (nth 1 item))))

(defun lispm-ui-file-dialog--directory-only-p (dialog)
  "Return non-nil when DIALOG chooses a folder rather than a file."
  (eq (lispm-ui-file-dialog--dialog-predicate dialog) #'file-directory-p))

(defun lispm-ui-file-dialog--choose (dialog)
  "Choose DIALOG's item selected, or its folder when choosing a folder."
  (if (lispm-ui-file-dialog--directory-only-p dialog)
      (if-let* ((item (lispm-ui-file-dialog--item dialog)))
          (file-name-as-directory (nth 1 item))
        (lispm-ui-file-dialog--dialog-directory dialog))
    (lispm-ui-file-dialog--open dialog)))

(defun lispm-ui-file-dialog--type (dialog char)
  "Select DIALOG's first item whose name starts with the letters typed, CHAR
the last: letters typed within a second of each other make one name."
  (pcase-let ((`(,typed . ,now)
               (lispm-ui-frp-type-select-step
                (cons (lispm-ui-file-dialog--dialog-typed dialog)
                      (lispm-ui-file-dialog--dialog-typed-at dialog))
                (downcase char) 1.0)))
    (setf (lispm-ui-file-dialog--dialog-typed dialog) typed
          (lispm-ui-file-dialog--dialog-typed-at dialog) now)
    (when-let* ((index (seq-position (lispm-ui-file-dialog--dialog-items dialog) typed
                                     (lambda (item typed) (string-prefix-p typed (downcase (car item)))))))
      (lispm-ui-file-dialog--select dialog index))))

(defun lispm-ui-file-dialog--places ()
  "Return the usual places, which the Shortcuts button pops up: (NAME . FOLDER)
for each that is there."
  (seq-filter (lambda (place) (file-directory-p (cdr place)))
              (list (cons (lispm-ui-tr "Desktop") "~/Desktop/")
                    (cons (lispm-ui-tr "Home") "~/")
                    (cons (lispm-ui-tr "Documents") "~/Documents/")
                    (cons (lispm-ui-tr "Downloads") "~/Downloads/")
                    (cons (lispm-ui-tr "Pictures") "~/Pictures/"))))

(defun lispm-ui-file-dialog--recent (dialog)
  "Return the files chosen lately that DIALOG may choose, the last first."
  (let ((predicate (lispm-ui-file-dialog--dialog-predicate dialog)))
    (seq-filter (lambda (file) (and (file-regular-p file) (or (null predicate) (funcall predicate file))))
                lispm-ui-choose-recent)))

(defun lispm-ui-file-dialog--remember (file)
  "Put FILE first among the files chosen lately."
  (setq lispm-ui-choose-recent
        (seq-take (cons file (delete file lispm-ui-choose-recent)) lispm-ui-choose-recent-count)))

(defalias 'lispm-ui-choose-remember #'lispm-ui-file-dialog--remember)

(defun lispm-ui-file-dialog--date (time)
  "Return TIME as the list's Date Modified column shows it."
  (let ((days (- (time-to-days nil) (time-to-days time))))
    (cond ((= days 0) (lispm-ui-tr "Today"))
          ((= days 1) (lispm-ui-tr "Yesterday"))
          (t (lispm-ui-format-time "%-m/%-d/%y" time)))))

;;;; Keys

(defun lispm-ui-file-dialog--clean-path (raw)
  "Return trimmed single-line path candidate from RAW, or nil."
  (when (and (stringp raw) (not (string-match-p "[\n\r\0]" raw)))
    (let* ((trimmed (string-trim raw))
           (unquoted (if (and (>= (length trimmed) 2)
                              (string-prefix-p "\"" trimmed)
                              (string-suffix-p "\"" trimmed))
                         (substring trimmed 1 -1)
                       trimmed)))
      (and (not (string-empty-p unquoted)) unquoted))))

(defun lispm-ui-file-dialog--path-like-p (text)
  "Return non-nil when TEXT syntactically resembles a file or folder path."
  (and (stringp text)
       (string-match-p "\\`[~.]\\|/" text)
       t))

(defun lispm-ui-file-dialog--go-to-path (dialog raw &optional require-new-p)
  "Navigate DIALOG to existing folder or file RAW; return non-nil when moved.
When REQUIRE-NEW-P is non-nil, return nil if DIALOG already shows that target."
  (when-let* ((clean (lispm-ui-file-dialog--clean-path raw)))
    (let* ((cur-dir (or (lispm-ui-file-dialog--dialog-directory dialog)
                        default-directory))
           (expanded (expand-file-name clean cur-dir))
           (target (cond
                    ((file-directory-p expanded)
                     (cons (file-name-as-directory expanded) nil))
                    ((file-exists-p expanded)
                     (cons (file-name-directory expanded)
                           (file-name-nondirectory expanded))))))
      (when (and target
                 (not (and require-new-p
                           (equal (car target) cur-dir)
                           (or (null (cdr target))
                               (equal (cdr target)
                                      (car (lispm-ui-file-dialog--item dialog)))))))
        (lispm-ui-file-dialog--go dialog (car target) (cdr target))
        (when (and (null (cdr target))
                   (lispm-ui-file-dialog--directory-only-p dialog))
          (lispm-ui-file-dialog--select dialog nil))
        t))))

(defun lispm-ui-file-dialog--paste-path (dialog &optional require-new-p)
  "Navigate DIALOG to a file or folder path on the clipboard if valid."
  (let ((clip (lispm-ui-file-dialog--clean-path (ignore-errors (current-kill 0 t)))))
    (and (lispm-ui-file-dialog--path-like-p clip)
         (lispm-ui-file-dialog--go-to-path dialog clip require-new-p))))

(defun lispm-ui-file-dialog--prompt-path (dialog &optional start-dir)
  "Read a path starting from START-DIR and navigate DIALOG to it."
  (let* ((base (file-name-as-directory
                (expand-file-name
                 (or start-dir
                     (lispm-ui-file-dialog--dialog-directory dialog)
                     default-directory))))
         (chosen (condition-case nil
                     (let ((use-dialog-box nil)
                           (lispm-ui--intercepting t))
                       (lispm-ui-without-gui-action
                         (read-file-name (lispm-ui-tr "Folder: ") base base nil nil)))
                   (quit nil))))
    (and (stringp chosen)
         (or (lispm-ui-file-dialog--go-to-path dialog chosen)
             (let ((parent (file-name-directory (expand-file-name chosen base))))
               (and parent (file-directory-p parent)
                    (progn (lispm-ui-file-dialog--go dialog parent) t)))))))

(defun lispm-ui-file-dialog--key (dialog event)
  "Do what EVENT, a key, does in DIALOG.
Return the file chosen, `cancel', `ignore' when EVENT does nothing,
or nil while the dialog stays."
  (let ((rows lispm-ui-file-dialog-rows)
        (selected (or (lispm-ui-file-dialog--dialog-selected dialog) -1)))
    (pcase (lispm-ui-modal-role event)
      ('cancel 'cancel)
      ('confirm (lispm-ui-file-dialog--choose dialog))
      ('down (lispm-ui-file-dialog--select dialog (1+ selected)) nil)
      ('up (lispm-ui-file-dialog--select
            dialog
            (if (and (<= selected 0) (lispm-ui-file-dialog--directory-only-p dialog))
                nil
              (max 0 (1- selected))))
           nil)
      ('right (if (nth 2 (lispm-ui-file-dialog--item dialog))
                  (lispm-ui-file-dialog--open dialog)
                'ignore))
      ((or 'left 'back) (lispm-ui-file-dialog--up dialog) nil)
      (_
       (pcase event
         ((or ?\C-v 'next) (lispm-ui-file-dialog--select dialog (+ (max selected 0) rows)) nil)
         ('prior (lispm-ui-file-dialog--select dialog (max 0 (- selected rows))) nil)
         (?\M-v
          (unless (lispm-ui-file-dialog--paste-path dialog t)
            (lispm-ui-file-dialog--select dialog (max 0 (- selected rows))))
          nil)
         ((or ?\C-y ?\s-v 'yank)
          (if (lispm-ui-file-dialog--paste-path dialog) nil 'ignore))
         (?\C-l
          (if (lispm-ui-file-dialog--prompt-path dialog) nil 'ignore))
         (?/
          (if (lispm-ui-file-dialog--prompt-path dialog "/") nil 'ignore))
         ((or ?\M-< 'home) (lispm-ui-file-dialog--select dialog 0) nil)
         ((or ?\M-> 'end)
          (lispm-ui-file-dialog--select dialog (1- (length (lispm-ui-file-dialog--dialog-items dialog))))
          nil)
         (?~ (lispm-ui-file-dialog--go dialog "~/") nil)
         ((and (or ?\C-@ 'M-return 'C-return)
               (guard (lispm-ui-file-dialog--directory-only-p dialog)))
          (if (eq event ?\C-@)
              (progn (lispm-ui-file-dialog--select dialog nil) nil)
            (file-name-as-directory (lispm-ui-file-dialog--dialog-directory dialog))))
         ((pred characterp)
          (if (and (>= event ?\s) (< event 127) (not (eq event ?/)))
              (progn (lispm-ui-file-dialog--type dialog event) nil)
            'ignore))
         (_ 'ignore))))))

;;;; Layout

(defun lispm-ui-file-dialog--button-labels (dialog)
  "Return the labels of DIALOG's buttons, (CANCEL . DEFAULT): the default
button opens a folder selected and chooses a file."
  (cons (lispm-ui-tr "Cancel")
        (if (and (nth 2 (lispm-ui-file-dialog--item dialog))
                 (not (lispm-ui-file-dialog--directory-only-p dialog)))
            (lispm-ui-tr "Open")
          (lispm-ui-tr "Choose"))))

(defun lispm-ui-file-dialog--layout ()
  "Return where the dialog draws its parts, a plist of (X Y WIDTH HEIGHT)
in pixels from its outline's top left, and its :width and :height.
They stand as Navigation Services stood them: the pop-up menu of folders
at the top left, the Shortcuts and Recent buttons at the top right, the
list under them, its :header, :rows and :scroll bar, the :preview
beside it, and the buttons at the bottom right, the default
\(:choose) last, its ring outside its place."
  (let* ((w lispm-ui-file-dialog-width)
         (body (1+ lispm-ui-title-bar-height))
         (list-y (+ body 41))
         (list-w 260)
         (rows-h (* lispm-ui-file-dialog-rows lispm-ui-file-dialog-row-height))
         (list-h (+ 1 lispm-ui-list-header-height rows-h 1))
         (rows-y (+ list-y 1 lispm-ui-list-header-height))
         (pane-x (+ 15 list-w 5))
         (right (- w 15))
         (buttons-y (+ list-y list-h 16))
         (labels (list (lispm-ui-tr "Cancel") (lispm-ui-tr "Open") (lispm-ui-tr "Choose")))
         (choose-w (max (lispm-ui-push-button-width (nth 1 labels))
                        (lispm-ui-push-button-width (nth 2 labels))))
         (cancel-w (lispm-ui-push-button-width (nth 0 labels)))
         (choose-x (- right 3 choose-w)))
    (list :width w :height (+ buttons-y lispm-ui-button-height 15)
          :location (list 17 (+ body 13) 193 lispm-ui-button-height)
          :shortcuts (list (- right 31 4 31) (+ body 10) 31 27)
          :recent (list (- right 31) (+ body 10) 31 27)
          :list (list 15 list-y list-w list-h)
          :header (list 16 (1+ list-y) (- list-w 2) lispm-ui-list-header-height)
          :rows (list 16 rows-y (- list-w 2 lispm-ui-scroll-width) rows-h)
          :date 96
          :scroll (list (- (+ 15 list-w) lispm-ui-scroll-width) rows-y
                        lispm-ui-scroll-width (1+ rows-h))
          :preview (list pane-x list-y (- right pane-x) list-h)
          :cancel (list (- choose-x 3 lispm-ui-alert-button-gap cancel-w) buttons-y cancel-w
                        lispm-ui-button-height)
          :choose (list choose-x buttons-y choose-w lispm-ui-button-height))))

(defun lispm-ui-file-dialog--hit (dialog layout x y)
  "Return what of DIALOG, laid out as LAYOUT says, is at X, Y: `location',
`shortcuts', `recent', `cancel' or `choose'; (header . COLUMN), COLUMN
`name', `date' or `direction'; (row . INDEX) of an item; (scroll .
PART), PART `up', `down', `page-up', `page-down' or `thumb'; or nil."
  (cl-flet ((in (part) (lispm-ui-modal-inside-p (plist-get layout part) x y)))
    (cond
     ((in :location) 'location)
     ((in :shortcuts) 'shortcuts)
     ((in :recent) 'recent)
     ((in :cancel) 'cancel)
     ((in :choose) 'choose)
     ((in :header)
      (pcase-let ((`(,left ,_ ,width ,_) (plist-get layout :header)))
        (cons 'header (cond ((>= x (- (+ left width) 16)) 'direction)
                            ((>= x (- (+ left width) 16 (plist-get layout :date))) 'date)
                            (t 'name)))))
     ((in :rows)
      (let ((index (+ (lispm-ui-file-dialog--dialog-top dialog)
                      (/ (- y (nth 1 (plist-get layout :rows))) lispm-ui-file-dialog-row-height))))
        (when (< index (length (lispm-ui-file-dialog--dialog-items dialog)))
          (cons 'row index))))
     ((in :scroll)
      (pcase-let* ((`(,_ ,top ,_ ,height) (plist-get layout :scroll))
                   (bar (lispm-ui-scroll-layout height))
                   (at (- y top))
                   (thumb (lispm-ui-file-dialog--thumb dialog height)))
        (cons 'scroll
              (cond ((>= at (plist-get bar :down)) 'down)
                    ((>= at (plist-get bar :up)) 'up)
                    ((null thumb) nil)
                    ((< at (car thumb)) 'page-up)
                    ((>= at (+ (car thumb) (cdr thumb))) 'page-down)
                    (t 'thumb))))))))

(defun lispm-ui-file-dialog--thumb (dialog height)
  "Return the thumb of DIALOG's scroll bar HEIGHT tall, see
`lispm-ui-scroll-thumb', or nil when every item shows."
  (let ((top (lispm-ui-file-dialog--dialog-top dialog)))
    (lispm-ui-scroll-thumb height top (+ top lispm-ui-file-dialog-rows)
                           0 (length (lispm-ui-file-dialog--dialog-items dialog)))))

;;;; Drawing

;; Only in an Emacs that draws images.
(declare-function image-size "image.c" (spec &optional pixels frame))

(defun lispm-ui-file-dialog--svg-embeddable-type-p (type)
  "Return non-nil when image TYPE can be embedded directly into an SVG."
  (and (memq type '(png jpeg gif webp svg)) t))

(defun lispm-ui-file-dialog--converted-png-bytes (file)
  "Convert image FILE to PNG bytes via `sips' or `ffmpeg', or return nil."
  (let ((tmp (make-temp-file "lispm-ui-preview-" nil ".png")))
    (unwind-protect
        (when (and (cond ((and (eq system-type 'darwin) (executable-find "sips"))
                          (zerop (call-process "sips" nil nil nil "-Z" "512"
                                               "-s" "format" "png"
                                               (expand-file-name file) "--out" tmp)))
                         ((executable-find "ffmpeg")
                          (zerop (call-process "ffmpeg" nil nil nil "-v" "error" "-y"
                                               "-i" (expand-file-name file)
                                               "-vf" "scale='min(512,iw)':-2"
                                               "-frames:v" "1" tmp))))
                   (file-readable-p tmp)
                   (> (or (file-attribute-size (file-attributes tmp)) 0) 0))
          (with-temp-buffer
            (set-buffer-multibyte nil)
            (insert-file-contents-literally tmp)
            (buffer-string)))
      (ignore-errors (delete-file tmp)))))

(defun lispm-ui-file-dialog--picture (dialog file)
  "Return the picture in FILE as DIALOG previews it, (DATA TYPE WIDTH
HEIGHT), DATA its bytes, or nil where it cannot be shown.  Each is read
once while the dialog is open."
  (let ((pictures (lispm-ui-file-dialog--dialog-pictures dialog)))
    (with-memoization (gethash file pictures)
      (ignore-errors
        (when (and (display-images-p)
                   (< (or (file-attribute-size (file-attributes file)) 0) lispm-ui-file-dialog-preview-limit))
          (let* ((type (image-supported-file-p file))
                 (size (and type (image-size (create-image file type) t))))
            (when size
              (if (lispm-ui-file-dialog--svg-embeddable-type-p type)
                  (list (with-temp-buffer
                          (set-buffer-multibyte nil)
                          (insert-file-contents-literally file)
                          (buffer-string))
                        type (car size) (cdr size))
                (when-let* ((png-bytes (lispm-ui-file-dialog--converted-png-bytes file)))
                  (list png-bytes 'png (car size) (cdr size)))))))))))

(defun lispm-ui-file-dialog--draw-picture (svg dialog rect palette)
  "Draw on SVG the preview of DIALOG's item selected in RECT, the pane's
inside, and its size under it, if it is a picture."
  (when-let* (((lispm-ui-file-dialog--dialog-preview dialog))
              (item (lispm-ui-file-dialog--item dialog))
              ((not (nth 2 item)))
              (picture (lispm-ui-file-dialog--picture dialog (nth 1 item))))
    (pcase-let* ((`(,data ,type ,pw ,ph) picture)
                 (`(,x ,y ,w ,h) rect)
                 (room-h (- h 22))
                 (scale (min 1.0 (/ (float w) pw) (/ (float room-h) ph)))
                 (iw (max 1 (round (* pw scale))))
                 (ih (max 1 (round (* ph scale))))
                 (ix (+ x (/ (- w iw) 2)))
                 (iy (+ y (/ (- room-h ih) 2))))
      (svg-embed svg data (format "image/%s" (pcase type ('svg "svg+xml") (_ type))) t
                 :x ix :y iy :width iw :height ih)
      (lispm-ui-svg-content svg (format "%d × %d" pw ph)
                            (+ x (/ (- w (lispm-ui-text-width
                                          (format "%d × %d" pw ph)
                                          'lispm-ui-small))
                                    2))
                            (+ y room-h 4) 16 (plist-get palette :muted)
                            'lispm-ui-small))))

(defun lispm-ui-file-dialog--draw-title (svg width title palette)
  "Draw on SVG a movable modal window's title bar WIDTH wide reading TITLE,
inside the outline: ridges either side of the title, and no boxes."
  (let* ((label (let ((label (copy-sequence title)))
                  (add-face-text-property 0 (length label) 'lispm-ui-title t label)
                  label))
         (layout (lispm-ui-title-layout
                  width (lispm-ui-text-width label 'lispm-ui-title)
                  '(nil nil nil)))
         (label (lispm-ui-text-fit label (plist-get layout :title))))
    (lispm-ui-svg-embed
     svg (lispm-ui-draw-title-part palette width :active t :lead t :trail t
                                   :ridges (plist-get layout :ridges)
                                   :label label :label-x (plist-get layout :label-x))
     1 1 width lispm-ui-title-bar-height)))

(defun lispm-ui-file-dialog--draw-location (svg dialog rect palette)
  "Draw on SVG in RECT the pop-up menu of the folder DIALOG shows: the
folder's icon and name, and the menu's arrows."
  (pcase-let* ((`(,x ,y ,w ,_) rect)
               (state (and (eq (lispm-ui-file-dialog--dialog-pressed dialog) 'location) 'pressed))
               (directory (lispm-ui-file-dialog--dialog-directory dialog))
               (name (or (file-name-nondirectory (directory-file-name directory)) ""))
               (label (concat (lispm-ui-icon "folder") " "
                              (lispm-ui-text-fit
                               (propertize (if (string-empty-p name) "/" name) 'face 'lispm-ui-title)
                               (- w 52)))))
    (lispm-ui-svg-embed svg (lispm-ui-draw-popup-button palette "" w :state state)
                        x y w lispm-ui-button-height)
    (lispm-ui-svg-content svg label (+ x 8) y lispm-ui-button-height
                          (plist-get (lispm-ui-push-button-colors palette state) :label)
                          'lispm-ui-title)))

(defun lispm-ui-file-dialog--draw-place-button (svg rect palette state kind)
  "Draw on SVG in RECT the bevel button of KIND, `shortcuts' or `recent', in
STATE: a disk for the usual places, a clock for the files chosen lately,
and the small arrow of a button popping up a menu."
  (pcase-let* ((`(,x ,y ,w ,h) rect)
               (ink (if (eq state 'disabled)
                        (lispm-ui-grey palette #x99)
                      (plist-get palette :outline))))
    (lispm-ui-svg-embed svg (lispm-ui-draw-bevel-button palette w h :state state)
                        x y w h)
    (if (eq kind 'shortcuts)
        (lispm-ui-svg-icon svg (lispm-ui-icon-file "disk") (+ x 5) (+ y 5) 16)
      (let ((cx (+ x 13)) (cy (+ y 13)))
        (svg-circle svg cx cy 6.5 :fill (if (eq state 'disabled)
                                            (lispm-ui-grey palette #xDD)
                                          (lispm-ui-grey palette #xFF))
                    :stroke ink)
        (svg-line svg cx cy cx (- cy 4) :stroke ink)
        (svg-line svg cx cy (+ cx 3) cy :stroke ink)))
    (svg-polygon svg (list (cons (+ x w -9) (+ y h -8)) (cons (+ x w -4) (+ y h -8))
                           (cons (+ x w -6.5) (+ y h -5.5)))
                 :fill ink)))

(defun lispm-ui-file-dialog--draw-list (svg dialog layout palette)
  "Draw on SVG DIALOG's list as LAYOUT places it: its headings, its rows,
the sorted column darker, the item selected in reverse, and its scroll
bar."
  (pcase-let* ((grey (lambda (level) (lispm-ui-grey palette level)))
               (`(,lx ,ly ,lw ,lh) (plist-get layout :list))
               (`(,hx ,hy ,hw ,hh) (plist-get layout :header))
               (`(,rx ,ry ,rw ,_) (plist-get layout :rows))
               (`(,sx ,sy ,sw ,sh) (plist-get layout :scroll))
               (date-w (plist-get layout :date))
               (name-w (- rw date-w))
               (by-date (eq (lispm-ui-file-dialog--dialog-sort dialog) 'date))
               (items (lispm-ui-file-dialog--dialog-items dialog))
               (top (lispm-ui-file-dialog--dialog-top dialog))
               (text (plist-get palette :text)))
    (lispm-ui-svg-fill svg lx ly lw lh (plist-get palette :outline))
    (cl-flet ((heading (label width)
                ;; A heading longer than its column is cut short, as a
                ;; longer language's may be.
                (lispm-ui-text-fit (propertize label 'face 'lispm-ui-list) width)))
      (lispm-ui-svg-embed
       svg (lispm-ui-draw-list-header
            palette (list (list (heading (lispm-ui-tr "Name") (- name-w 34)) name-w (not by-date) 28)
                          (list (heading (lispm-ui-tr "Date Modified") (- date-w 10)) date-w by-date 6)))
       hx hy hw hh))
    (dotimes (row lispm-ui-file-dialog-rows)
      (let ((y (+ ry (* row lispm-ui-file-dialog-row-height)))
            (index (+ top row)))
        (lispm-ui-svg-fill svg rx y name-w (1- lispm-ui-file-dialog-row-height)
                           (funcall grey (if by-date #xEE #xDD)))
        (lispm-ui-svg-fill svg (+ rx name-w) y date-w (1- lispm-ui-file-dialog-row-height)
                           (funcall grey (if by-date #xDD #xEE)))
        (lispm-ui-svg-row svg rx (+ rx rw -1) (+ y lispm-ui-file-dialog-row-height -1)
                          (funcall grey #xFF))
        (when-let* ((item (nth index items)))
          (pcase-let* ((`(,name ,file ,folder ,time) item)
                       (selected (eql index (lispm-ui-file-dialog--dialog-selected dialog)))
                       (label (lispm-ui-text-fit (propertize name 'face 'lispm-ui-list)
                                                 (- name-w 34)))
                       (label-w (lispm-ui-text-width label 'lispm-ui-list)))
            (lispm-ui-svg-icon
             svg (lispm-ui-icon-file (if folder "folder" (lispm-ui-file-icon-name file)))
             (+ rx 8) (+ y 2) 16)
            (when selected
              (lispm-ui-svg-fill svg (+ rx 26) (+ y 2) (+ label-w 4) 15 (plist-get palette :outline)))
            (lispm-ui-svg-content svg label (+ rx 28) y (1- lispm-ui-file-dialog-row-height)
                                  (if selected (funcall grey #xFF) text)
                                  'lispm-ui-list)
            (lispm-ui-svg-content svg (lispm-ui-file-dialog--date time) (+ rx name-w 6) y
                                  (1- lispm-ui-file-dialog-row-height) text
                                  'lispm-ui-list)))))
    (lispm-ui-svg-embed
     svg (lispm-ui-draw-scroll-bar palette sh (lispm-ui-file-dialog--thumb dialog sh) t)
     sx sy sw sh)))

(defun lispm-ui-file-dialog-draw (dialog palette)
  "Return an SVG of DIALOG in PALETTE, laid out by `lispm-ui-file-dialog--layout'.
It is drawn as Mac OS 9 drew a movable modal window: outlined, its title
bar ridged either side of its title and holding no boxes, its body
grey, lit along its top and left inside and shaded along its bottom
and right; the controls as Navigation Services drew them."
  (let* ((layout (lispm-ui-file-dialog--layout))
         (w (plist-get layout :width))
         (h (plist-get layout :height))
         (svg (svg-create w h))
         (grey (lambda (level) (lispm-ui-grey palette level)))
         (pressed (lispm-ui-file-dialog--dialog-pressed dialog))
         (labels (lispm-ui-file-dialog--button-labels dialog))
         (body (1+ lispm-ui-title-bar-height)))
    (lispm-ui-svg-fill svg 0 0 w h (plist-get palette :outline))
    (lispm-ui-svg-fill svg 1 1 (- w 2) (- h 2) (funcall grey #xDD))
    (lispm-ui-file-dialog--draw-title svg (- w 2) (lispm-ui-file-dialog--dialog-title dialog) palette)
    (lispm-ui-svg-row svg 2 (- w 4) (1+ body) (funcall grey #xFF))
    (lispm-ui-svg-column svg 2 (1+ body) (- h 4) (funcall grey #xFF))
    (lispm-ui-svg-row svg 3 (- w 3) (- h 3) (funcall grey #x99))
    (lispm-ui-svg-column svg (- w 3) (+ body 2) (- h 3) (funcall grey #x99))
    (lispm-ui-file-dialog--draw-location svg dialog (plist-get layout :location) palette)
    (lispm-ui-file-dialog--draw-place-button svg (plist-get layout :shortcuts) palette
                                             (and (eq pressed 'shortcuts) 'pressed) 'shortcuts)
    (lispm-ui-file-dialog--draw-place-button svg (plist-get layout :recent) palette
                                             (cond ((eq pressed 'recent) 'pressed)
                                                   ((null (lispm-ui-file-dialog--recent dialog)) 'disabled))
                                             'recent)
    (lispm-ui-file-dialog--draw-list svg dialog layout palette)
    ;; The preview pane, sunk into the body.
    (pcase-let ((`(,x ,y ,pw ,ph) (plist-get layout :preview)))
      (lispm-ui-svg-row svg x (+ x pw -2) y (funcall grey #x88))
      (lispm-ui-svg-column svg x y (+ y ph -2) (funcall grey #x88))
      (lispm-ui-svg-row svg (1+ x) (+ x pw -1) (+ y ph -1) (funcall grey #xFF))
      (lispm-ui-svg-column svg (+ x pw -1) (1+ y) (+ y ph -1) (funcall grey #xFF))
      (lispm-ui-file-dialog--draw-picture svg dialog (list (+ x 8) (+ y 8) (- pw 16) (- ph 16)) palette))
    (pcase-dolist (`(,part ,label ,default) `((:cancel ,(car labels) nil) (:choose ,(cdr labels) t)))
      (pcase-let ((`(,x ,y ,bw ,_) (plist-get layout part)))
        (lispm-ui-svg-push-button
         svg x y palette label bw
         :default default
         :state (cond ((eq pressed (intern (substring (symbol-name part) 1))) 'pressed)
                      ((and default
                            (null (lispm-ui-file-dialog--item dialog))
                            (not (lispm-ui-file-dialog--directory-only-p dialog)))
                       'disabled)))))
    svg))

(defun lispm-ui-file-dialog--show (frame dialog)
  "Show DIALOG in its popup FRAME, drawn anew."
  (when (frame-live-p frame)
    (lispm-ui-popup-fill
     frame (propertize " " 'display (lispm-ui-svg-image
                                     (lispm-ui-file-dialog-draw dialog lispm-ui-current-palette))))
    (redisplay t)))

;;;; The mouse

(defun lispm-ui-file-dialog--at (event frame dialog)
  "Return what of DIALOG, shown in FRAME, mouse EVENT is over, see
`lispm-ui-file-dialog--hit'; nil when it is not over FRAME."
  (when-let* ((position (lispm-ui-modal-over event frame))
              (xy (posn-x-y position)))
    (lispm-ui-file-dialog--hit dialog (lispm-ui-file-dialog--layout) (car xy) (cdr xy))))

(defun lispm-ui-file-dialog--hold (frame dialog part)
  "Hold PART of DIALOG, shown in FRAME, pressed while the mouse stays down
over it; return non-nil when it rose over it."
  (lispm-ui-modal-hold
   (lambda (event) (equal (lispm-ui-file-dialog--at event frame dialog) part))
   (lambda (down)
     (setf (lispm-ui-file-dialog--dialog-pressed dialog) (and down part))
     (lispm-ui-file-dialog--show frame dialog))))

(defun lispm-ui-file-dialog--menu (frame dialog part items)
  "Pop up ITEMS under PART of DIALOG, shown in FRAME, held pressed while the
menu is open; return the item chosen, or nil."
  (pcase-let ((`(,x ,y ,_ ,h) (plist-get (lispm-ui-file-dialog--layout) part))
              (`(,fx . ,fy) (frame-position frame)))
    (setf (lispm-ui-file-dialog--dialog-pressed dialog) (intern (substring (symbol-name part) 1)))
    (lispm-ui-file-dialog--show frame dialog)
    (unwind-protect
        (let ((lispm-ui-menu-parent (or (and (framep frame) (frame-live-p frame) (frame-parent frame))
                                        (selected-frame))))
          (lispm-ui-menu-choose items (+ fx x) (+ fy y h)))
      (setf (lispm-ui-file-dialog--dialog-pressed dialog) nil))))

(defun lispm-ui-file-dialog--folder-icon ()
  "Return the image of a folder's small icon, for a menu item."
  (create-image (lispm-ui-icon-file "folder") nil nil :ascent 'center))

(defun lispm-ui-file-dialog--path-items (dialog)
  "Return the menu of the folders holding the one DIALOG shows, it first."
  (let ((folders nil)
        (directory (lispm-ui-file-dialog--dialog-directory dialog)))
    (while directory
      (push directory folders)
      (setq directory (lispm-ui-file-dialog--parent directory)))
    (mapcar (lambda (folder)
              (let ((name (file-name-nondirectory (directory-file-name folder))))
                (list :label (if (string-empty-p name) "/" name) :value folder
                      :icon (lispm-ui-file-dialog--folder-icon))))
            (nreverse folders))))

(defun lispm-ui-file-dialog--shortcut (frame dialog &optional keyboard)
  "Pop up the usual places under DIALOG's Shortcuts button, in FRAME, and go
to the one chosen.  KEYBOARD says the keyboard asked: nothing is held."
  (when-let* ((item (if keyboard
                        (pcase-let ((`(,x ,y ,_ ,h) (plist-get (lispm-ui-file-dialog--layout) :shortcuts))
                                    (`(,fx . ,fy) (frame-position frame))
                                    (lispm-ui-menu-parent (or (and (framep frame) (frame-live-p frame)
                                                                   (frame-parent frame))
                                                              (selected-frame))))
                          (lispm-ui-menu-choose (lispm-ui-file-dialog--place-items) (+ fx x) (+ fy y h)))
                      (lispm-ui-file-dialog--menu frame dialog :shortcuts
                                                  (lispm-ui-file-dialog--place-items)))))
    (let ((value (plist-get item :value)))
      (if (eq value 'prompt)
          (lispm-ui-file-dialog--prompt-path dialog)
        (lispm-ui-file-dialog--go dialog value)))))

(defun lispm-ui-file-dialog--place-items ()
  "Return the menu of the usual places and Go to Folder."
  (let ((places (mapcar (pcase-lambda (`(,name . ,folder))
                          (list :label name :value folder :icon (lispm-ui-file-dialog--folder-icon)))
                        (lispm-ui-file-dialog--places)))
        (go-item (list :label (lispm-ui-tr "Go to Folder…")
                       :key "/"
                       :value 'prompt
                       :icon (lispm-ui-file-dialog--folder-icon))))
    (if places
        (append places (list 'separator go-item))
      (list go-item))))

(defun lispm-ui-file-dialog--drag-thumb (frame dialog grab)
  "Drag DIALOG's scroll bar thumb, in FRAME, held GRAB pixels below its top,
the list following it, until the mouse rises."
  (pcase-let* ((`(,_ ,top ,_ ,height) (plist-get (lispm-ui-file-dialog--layout) :scroll))
               (track (plist-get (lispm-ui-scroll-layout height) :track-length))
               (count (length (lispm-ui-file-dialog--dialog-items dialog)))
               (room (- count lispm-ui-file-dialog-rows)))
    (catch 'done
      (while t
        (let ((event (lispm-ui-modal-read)))
          (when (and (mouse-movement-p event) (not noninteractive))
            (let (next)
              (while (and (setq next (lispm-ui-modal-read 0))
                          (mouse-movement-p next))
                (setq event next))
              (when next
                (push next unread-command-events))))
          (cond ((or (lispm-ui-modal-mouse-up-p event) (lispm-ui-modal-cancel-p event))
                 (throw 'done nil))
                ((mouse-movement-p event)
                 (when-let* ((position (lispm-ui-modal-over event frame))
                             (y (cdr (posn-x-y position)))
                             (thumb (lispm-ui-file-dialog--thumb dialog height)))
                   (let ((free (max 1 (- track (cdr thumb))))
                         (old (lispm-ui-file-dialog--dialog-top dialog)))
                     (lispm-ui-file-dialog--scroll-to
                      dialog (round (* room (/ (float (- y top grab)) free))))
                     (unless (= old (lispm-ui-file-dialog--dialog-top dialog))
                       (lispm-ui-file-dialog--show frame dialog)))))))))))

(defun lispm-ui-file-dialog--click (frame dialog event)
  "Do what mouse EVENT, a press, does in DIALOG, shown in FRAME.
Return the file chosen, `cancel', or nil while the dialog stays."
  (let ((double (memq 'double (event-modifiers event))))
    (pcase (lispm-ui-file-dialog--at event frame dialog)
      ('cancel (if (lispm-ui-file-dialog--hold frame dialog 'cancel) 'cancel 'ignore))
      ('choose (if (and (or (lispm-ui-file-dialog--item dialog)
                            (lispm-ui-file-dialog--directory-only-p dialog))
                        (lispm-ui-file-dialog--hold frame dialog 'choose))
                   (lispm-ui-file-dialog--choose dialog)
                 'ignore))
      ('location
       (when-let* ((item (lispm-ui-file-dialog--menu frame dialog :location
                                                     (lispm-ui-file-dialog--path-items dialog))))
         (lispm-ui-file-dialog--go dialog (plist-get item :value)))
       nil)
      ('shortcuts (lispm-ui-file-dialog--shortcut frame dialog) nil)
      ('recent
       (when-let* ((files (lispm-ui-file-dialog--recent dialog))
                   (item (lispm-ui-file-dialog--menu
                          frame dialog :recent
                          (mapcar (lambda (file)
                                    (list :label (file-name-nondirectory file) :value file
                                          :icon (create-image (lispm-ui-icon-file
                                                               (lispm-ui-file-icon-name file))
                                                              nil nil :ascent 'center)))
                                  files))))
         ;; The file is shown selected, its preview beside it, to be chosen.
         (let ((file (plist-get item :value)))
           (lispm-ui-file-dialog--go dialog (file-name-directory file) (file-name-nondirectory file))))
       nil)
      (`(header . ,column)
       (if (eq column 'direction)
           (setf (lispm-ui-file-dialog--dialog-descending dialog)
                 (not (lispm-ui-file-dialog--dialog-descending dialog)))
         (setf (lispm-ui-file-dialog--dialog-sort dialog) column))
       (lispm-ui-file-dialog--sort dialog)
       nil)
      (`(row . ,index)
       (lispm-ui-file-dialog--select dialog index)
       (when double (lispm-ui-file-dialog--open dialog)))
      (`(scroll . ,part)
       (let ((top (lispm-ui-file-dialog--dialog-top dialog)))
         (pcase part
           ('up (lispm-ui-file-dialog--scroll-to dialog (1- top)))
           ('down (lispm-ui-file-dialog--scroll-to dialog (1+ top)))
           ('page-up (lispm-ui-file-dialog--scroll-to dialog (- top lispm-ui-file-dialog-rows)))
           ('page-down (lispm-ui-file-dialog--scroll-to dialog (+ top lispm-ui-file-dialog-rows)))
           ('thumb
            (pcase-let* ((`(,_ ,bar-top ,_ ,height) (plist-get (lispm-ui-file-dialog--layout) :scroll))
                         (y (cdr (posn-x-y (event-start event)))))
              (lispm-ui-file-dialog--drag-thumb
               frame dialog (- y bar-top (car (lispm-ui-file-dialog--thumb dialog height))))))))
       nil)
      (_
       (if-let* (((lispm-ui-file-dialog--directory-only-p dialog))
                 (pos (lispm-ui-modal-over event frame))
                 (xy (posn-x-y pos))
                 ((lispm-ui-modal-inside-p (plist-get (lispm-ui-file-dialog--layout) :rows)
                                           (car xy) (cdr xy))))
           (progn (lispm-ui-file-dialog--select dialog nil) nil)
         'ignore)))))

;;;; The dialog

(defun lispm-ui-file-dialog--wheel-delta (event)
  "Return row scroll delta for wheel EVENT, or nil when not a vertical wheel."
  (let ((basic (or (ignore-errors (event-basic-type event)) (car-safe event))))
    (cond ((memq basic '(wheel-down mouse-5 double-wheel-down triple-wheel-down)) 3)
          ((memq basic '(wheel-up mouse-4 double-wheel-up triple-wheel-up)) -3))))

(defun lispm-ui-file-dialog--loop (frame dialog)
  "Read events for DIALOG, shown in FRAME, until a file is chosen or it is
cancelled; return the file, or nil."
  (track-mouse
    (catch 'done
      (while t
        (let* ((event (lispm-ui-modal-read))
               (wheel (lispm-ui-file-dialog--wheel-delta event))
               (result
                (cond
                 ((lispm-ui-modal-mouse-down-p event)
                  (unless (lispm-ui-modal-over event frame)
                    (lispm-ui-modal-raise frame))
                  (lispm-ui-file-dialog--click frame dialog event))
                 (wheel
                  (if (not (lispm-ui-modal-over event frame))
                      'ignore
                    (let ((old (lispm-ui-file-dialog--dialog-top dialog))
                          (delta (lispm-ui-modal-coalesce-wheel
                                  wheel #'lispm-ui-file-dialog--wheel-delta
                                  (lambda (ev) (lispm-ui-modal-over ev frame)))))
                      (lispm-ui-file-dialog--scroll-to dialog (+ old delta))
                      (if (= old (lispm-ui-file-dialog--dialog-top dialog))
                          'ignore
                        nil))))
                 ((eq (car-safe event) 'switch-frame)
                  (lispm-ui-modal-raise frame)
                  'ignore)
                 ((or (mouse-event-p event) (mouse-movement-p event)) 'ignore)
                 ((and (lispm-ui-modal-confirm-p event)
                       (or (lispm-ui-file-dialog--item dialog)
                           (lispm-ui-file-dialog--directory-only-p dialog)))
                  ;; Return presses the default button, which blinks.
                  (lispm-ui-modal-flash 'button
                                        (lambda ()
                                          (setf (lispm-ui-file-dialog--dialog-pressed dialog) 'choose)
                                          (lispm-ui-file-dialog--show frame dialog)))
                  (setf (lispm-ui-file-dialog--dialog-pressed dialog) nil)
                  (lispm-ui-file-dialog--key dialog event))
                 (t (lispm-ui-file-dialog--key dialog event)))))
          (pcase result
            ('cancel (throw 'done nil))
            ((pred stringp) (throw 'done result))
            ('ignore nil)
            (_
             (lispm-ui-modal-raise frame)
             (lispm-ui-file-dialog--show frame dialog))))))))

(cl-defun lispm-ui-file-dialog (&key title file directory predicate preview)
  "Show LispM UI's dialog choosing a file; return the file chosen, or nil.
TITLE titles it, by default \"Choose a File\".  It opens on FILE's
folder, FILE selected, else on DIRECTORY, by default `default-directory'.
It lists the folders, and the files PREDICATE, a function of a file's
name, takes, by default all; PREVIEW shows the picture selected beside
the list.  It sits over the upper middle of the selected frame, as Mac
OS 9's dialogs sat on the screen.  Where no dialog can be drawn, on a
text terminal or without a palette, the file is read in the minibuffer.
This is the default `lispm-ui-choose-file-function'."
  (let ((title (or title (lispm-ui-tr "Choose a File")))
        (directory (or (and file (file-name-directory file)) directory default-directory)))
    (if (not (lispm-ui-popup-graphic-p))
        (lispm-ui--choose-file-in-minibuffer title file directory predicate)
      (let* ((dialog (lispm-ui-file-dialog--make-dialog :title title :predicate predicate :preview preview))
             (parent (let ((f (or lispm-ui-menu-parent (selected-frame))))
                       (while (and (framep f) (frame-live-p f) (frame-parent f))
                         (setq f (frame-parent f)))
                       f))
             (frame (progn (lispm-ui-file-dialog--go dialog directory (and file (file-name-nondirectory file)))
                           (lispm-ui-popup-make-frame parent)))
             (layout (lispm-ui-file-dialog--layout)))
        (unwind-protect
            (progn
              (lispm-ui-file-dialog--show frame dialog)
              (lispm-ui-popup-set-size frame (plist-get layout :width) (plist-get layout :height))
              (lispm-ui-popup-show frame
                                   (/ (- (frame-pixel-width parent) (plist-get layout :width)) 2)
                                   (max 0 (/ (- (frame-pixel-height parent) (plist-get layout :height)) 3))
                                   'alert)
              (when-let* ((chosen (lispm-ui-file-dialog--loop frame dialog)))
                (lispm-ui-file-dialog--remember chosen)
                chosen))
          (lispm-ui-popup-dispose frame))))))

(provide 'lispm-ui-file-dialog)
;;; lispm-ui-file-dialog.el ends here
