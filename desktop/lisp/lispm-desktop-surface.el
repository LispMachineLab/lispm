;;; lispm-desktop-surface.el --- The desktop behind every window  -*- lexical-binding: t; -*-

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

;; Mac OS 9's desktop lay behind every window, and its icons opened the
;; disks, the applications and the Trash.  Here the desktop is a workspace
;; of its own, the one Emacs starts in, and one of the applications (see
;; lispm-desktop-apps.el): in front, its menus are File and Special.  Where another
;; workspace's main area holds nothing, the desktop's colour shows there,
;; without its icons, as the desktop seen through.
;;
;; Its icons stand down the right edge, where Mac OS 9 put them: the home
;; disk at the top, Emacs, the browser, the Applications folder, the App
;; Store and the Control Panels folder under it, the Trash in the bottom
;; corner.
;; A click selects an icon, darkening it and inverting its name, and a
;; double click opens it; the arrow keys select, Return or Command-O opens.
;; An icon is dragged anywhere on the desktop, a translucent copy of it
;; and its name following the mouse pixel by pixel while the icon itself
;; stays drawn selected, and is dropped on the grid the column lies on, in
;; the free cell nearest, once the button rises; Arrange Icons, in the
;; View menu and the desktop's right-click menu, puts every icon back
;; where it stood at first.
;;
;; An application's alias goes on the desktop from its menu, in the
;; Applications folder or the App Store (Make Alias on Desktop): it opens
;; the application as the application's own icon would, its name set in
;; italics, as Mac OS 9 set an alias's.  It takes the column's first free
;; cell, the column going on to the left once it reaches the Trash, and
;; leaves the desktop from its menu, with Command-Delete, or dragged onto
;; the Trash; the application stays.
;;
;;   window --size--> layout: each icon where it was put, from the edges
;;                    nearest it, or in the column; the Trash at the bottom
;;   icon --selected--> its SVG with every colour halved

;;; Code:

(require 'cl-lib)
(require 'color)
(require 'face-remap)
(require 'seq)
(require 'subr-x)
(require 'lispm-desktop-core)
(require 'lispm-desktop-look)
(require 'lispm-desktop-platinum)
(require 'lispm-ui-modal)
(require 'lispm-desktop-apps)
(require 'lispm-desktop-i18n)
(require 'lispm-desktop-tty-images)
(require 'lispm-ui-frp)
(require 'lispm-exec)

(declare-function lispm-desktop-browser-show "lispm-desktop-browser" ())
(declare-function lispm-desktop-settings-open-folder "lispm-desktop-settings" ())
(declare-function lispm-browser-available-p "lispm-browser" ())
(declare-function lispm-desktop-editor-activate "lispm-desktop-editor" ())
(declare-function lispm-desktop-finder-home "lispm-desktop-finder" ())
(declare-function lispm-desktop-finder-open-directory "lispm-desktop-finder" (directory))
(declare-function lispm-desktop-finder-shown-p "lispm-desktop-finder" ())
(declare-function lispm-desktop-finder-open "lispm-desktop-finder" (&optional external))
(declare-function lispm-desktop-finder-close "lispm-desktop-finder" ())
(declare-function lispm-desktop-finder--buffer "lispm-desktop-finder" ())
(declare-function lispm-desktop-finder-real-p "lispm-desktop-finder" ())
(declare-function lispm-desktop-finder-trash-label "lispm-desktop-finder" ())
(declare-function lispm-desktop-finder-trash-p "lispm-desktop-finder" ())
(declare-function lispm-desktop-finder-alias-p "lispm-desktop-finder" ())
(defvar lispm-desktop-finder--selected)
(defvar lispm-desktop-finder--had-focus)
(declare-function lispm-desktop-main-area--windows "lispm-desktop-interface" ())

(defconst lispm-desktop-buffer-name " *Desktop*"
  "Name of the desktop's buffer; the leading space keeps it out of buffer lists.")

(defconst lispm-desktop-empty-buffer-name " *Desktop Background*"
  "Name of the buffer showing the desktop's colour without its icons.
A workspace's main area shows it where it holds nothing else.")

(defconst lispm-desktop-tab-name "Desktop"
  "Name of the desktop's own workspace.")

(defun lispm-desktop--browser-p ()
  "Return non-nil when the embedded browser can run in this Emacs."
  (and (fboundp 'lispm-browser-available-p) (lispm-browser-available-p)))

(defvar lispm-desktop-items
  `((home :label ,(lispm-desktop-tr-noop "Home") :icon "hard-disk-32" :command lispm-desktop-finder-home
          :help ,(lispm-desktop-tr-noop "Your home folder, in a Finder window"))
    (editor :label "Emacs" :icon emacs :command lispm-desktop-editor-activate
            :help ,(lispm-desktop-tr-noop "The editor: your projects, agents and shells"))
    (browser :label ,(lispm-desktop-tr-noop "Browser") :icon "netscape" :command lispm-desktop-browser-show
             :visible lispm-desktop--browser-p :help ,(lispm-desktop-tr-noop "The web browser"))
    (applications :label ,(lispm-desktop-tr-noop "Applications") :icon "applications-32"
                  :command lispm-desktop-store-open-applications
                  :help ,(lispm-desktop-tr-noop "The applications installed, and the App Store installing more"))
    (store :label "App Store" :icon "app-store-32" :command lispm-desktop-store-show
           :help ,(lispm-desktop-tr-noop "Applications and extensions to install"))
    (control-panels :label ,(lispm-desktop-tr-noop "Control Panels") :icon "control-panels-32"
                    :command lispm-desktop-settings-open-folder
                    :help ,(lispm-desktop-tr-noop "The control panels: appearance, desktop, keyboard, Internet"))
    (trash :label ,(lispm-desktop-tr-noop "Trash") :icon-function lispm-desktop--trash-icon
           :command lispm-desktop-open-trash :bottom t :help ,(lispm-desktop-tr-noop "What was thrown away")))
  "The desktop's icons, from the top: (KEY . PROPERTIES).
:label names an icon, :icon is as `lispm-ui-icon-file' takes it
\(the 32-pixel drawing, or Emacs's own scalable icon), or :icon-function
returns it as it changes, as the Trash's does; :command opens it
and :help describes it.  :label and :help are in English, translated
where shown, see `lispm-desktop--item-label'.  :visible, when given, is a
function deciding whether the icon shows; :bottom puts it in the bottom
corner, as Mac OS 9 kept the Trash there.  An icon whose key is an
application's, as Emacs's, stands for it: no alias of it is made, see
`lispm-desktop-aliases'.")

(defun lispm-desktop--item-label (spec)
  "Return the name of the desktop icon whose properties are SPEC, in the
language LispM speaks: an alias's is its application's."
  (if-let* ((app (plist-get spec :alias)))
      (or (lispm-desktop-apps-name app) (symbol-name app))
    (lispm-desktop-tr (plist-get spec :label))))

(defun lispm-desktop--item-help (spec)
  "Return what the desktop icon whose properties are SPEC is, in the
language LispM speaks."
  (if (plist-get spec :alias)
      (lispm-desktop-tr "An alias of %s" (lispm-desktop--item-label spec))
    (lispm-desktop-tr (plist-get spec :help))))

(defconst lispm-desktop-icon-size 32
  "Side in pixels of a desktop icon.")

(defconst lispm-desktop-column 80
  "Width in pixels of the column the icons stand in, their names included.")

(defconst lispm-desktop-margin 12
  "Pixels between the icons' column and the desktop's top, right and bottom.")

(defconst lispm-desktop-gap 18
  "Pixels between an icon's name and the next icon.")

;;;; Commands the icons run

(defun lispm-desktop--trash-directory ()
  "Return the directory holding the Trash's files."
  (if (lispm-desktop-macos-p)
      (expand-file-name "~/.Trash")
    (expand-file-name "Trash/files" (or (getenv "XDG_DATA_HOME") "~/.local/share"))))

(defun lispm-desktop-open-trash ()
  "Open the Trash: in the file manager where Emacs may read it.
macOS lets only programs with Full Disk Access read the Trash; without it,
the system's own Trash window opens instead.  Readable, it opens in a
Finder window."
  (interactive)
  (let ((directory (lispm-desktop--trash-directory)))
    (if (ignore-errors (directory-files directory))
        (lispm-desktop-finder-open-directory directory)
      (if (lispm-desktop-macos-p)
          (call-process "open" nil 0 nil directory)
        (user-error (lispm-desktop-tr "The Trash cannot be read: %s") directory)))))

;;;; The Trash

(defvar lispm-desktop--trash-full nil
  "Non-nil when the Trash was last found holding something.")

(defvar lispm-desktop-trash-full-signal (lispm-ui-signal nil #'eq)
  "Reactive FRP signal holding non-nil when the Trash holds items.")

(defvar lispm-desktop--trash-watch nil
  "File-notify descriptor watching the Trash directory when readable.")

(defun lispm-desktop-trash-full-p ()
  "Return non-nil when the Trash holds something.
Where Emacs may read the Trash its items are counted.  macOS lets only
programs with Full Disk Access read it, but it can still be measured: on
APFS a folder's link count is two more than its entries, and the one
hidden entry an emptied Trash keeps, Finder's .DS_Store, can be looked
for by name."
  (let ((directory (lispm-desktop--trash-directory)))
    ;; Two names are enough: only one of them can be Finder's .DS_Store.
    (if-let* ((names (ignore-errors
                       (directory-files directory nil directory-files-no-dot-files-regexp t 2))))
        (and (seq-remove (lambda (name) (equal name ".DS_Store")) names) t)
      (when-let* ((attributes (file-attributes directory)))
        (> (- (file-attribute-link-number attributes) 2
              (if (file-exists-p (expand-file-name ".DS_Store" directory)) 1 0))
           0)))))

(defun lispm-desktop--trash-icon ()
  "Return the Trash's icon: full or empty, as it was last found."
  (if lispm-desktop--trash-full "trash-full-32" "trash-32"))

(defun lispm-desktop-check-trash ()
  "Look whether the Trash holds something, and redraw the desktop when that
changed, as Mac OS 9's Trash bulged once something was thrown away."
  (let ((full (lispm-desktop-trash-full-p)))
    (unless (eq full lispm-desktop--trash-full)
      (setq lispm-desktop--trash-full full)
      (lispm-ui-signal-set lispm-desktop-trash-full-signal full)
      (when (get-buffer lispm-desktop-buffer-name)
        (lispm-desktop--render)))))

(defvar lispm-desktop--trash-timer nil
  "Timer looking at the Trash every few seconds.")

(defun lispm-desktop--trash-tick ()
  "Look at the Trash while the desktop is shown: hidden, as in Focus Mode
or with an application out on its own, its icon is nowhere to be seen."
  (when (and (lispm-desktop-icon-side)
             (get-buffer-window lispm-desktop-buffer-name 'visible))
    (lispm-desktop-check-trash)))

;;;; Settings

(defvar lispm-desktop-surface-settings-signal (lispm-ui-signal nil #'equal)
  "Reactive FRP signal snapshotting desktop surface appearance settings.")

(defun lispm-desktop--sync-settings-signal ()
  "Update `lispm-desktop-surface-settings-signal' with current surface settings."
  (when (and (boundp 'lispm-desktop-color)
             (boundp 'lispm-desktop-picture)
             (boundp 'lispm-desktop-picture-position)
             (boundp 'lispm-desktop-icon-places)
             (boundp 'lispm-desktop-aliases))
    (lispm-ui-signal-set
     lispm-desktop-surface-settings-signal
     (list lispm-desktop-color lispm-desktop-picture lispm-desktop-picture-position
           lispm-desktop-icon-places lispm-desktop-aliases))))

(defun lispm-desktop--setting-changed (&rest _)
  "Redraw the desktop once one of its settings changed."
  (run-at-time 0 nil
               (lambda ()
                 (lispm-ui-frp-batch
                   (lispm-desktop--sync-settings-signal)
                   (lispm-desktop--paint)))))

(defcustom lispm-desktop-color nil
  "Colour of the desktop, or nil for the theme's background tinted with its
accent.  `lispm-desktop-picture', when set, lies over it."
  :type '(choice (const :tag "From the theme" nil) color)
  :group 'lispm-desktop)

(defcustom lispm-desktop-picture nil
  "A picture covering the desktop, an image file, or nil for none.
`lispm-desktop-picture-position' says how it covers it."
  :type '(choice (const :tag "None" nil) file)
  :group 'lispm-desktop)

(defcustom lispm-desktop-picture-position 'fill
  "How `lispm-desktop-picture' covers the desktop, as Mac OS 9's Desktop
Pictures placed one: `fill' the whole desktop, cropped to it; `fit' it
whole, the desktop's colour around; `center' at its own size; `tile'
repeated over the desktop."
  :type '(choice (const fill) (const fit) (const center) (const tile))
  :group 'lispm-desktop)

(defcustom lispm-desktop-icon-places nil
  "Where the desktop's icons were put, by key of `lispm-desktop-items':
\((KEY . PLACE) ...).  PLACE gives the pixels between the icon, its name
included, and the desktop's edges nearest it: :left or :right, and :top
or :bottom, so an icon near the right edge stays there as the desktop
changes size.  Icons with no place stand in the column at the right edge.
Dragging an icon sets this."
  :type '(alist :key-type symbol :value-type plist)
  :group 'lispm-desktop)

(defcustom lispm-desktop-aliases nil
  "Applications whose aliases stand on the desktop, by key of
`lispm-desktop-apps', in the order they were made.  An alias's key on
the desktop is its application's, as in `lispm-desktop-icon-places'; it
shows while its application is one, as the Applications folder lists it,
see `lispm-desktop--alias-app-p'.  Making and removing an alias sets
this, see `lispm-desktop-make-alias'."
  :type '(repeat symbol)
  :group 'lispm-desktop)

(defun lispm-desktop-picture-file-p (&optional file)
  "Return expanded FILE (or `lispm-desktop-picture') when it is a regular file."
  (let ((target (or file lispm-desktop-picture)))
    (when (and (stringp target) (not (string-empty-p target)))
      (let ((expanded (expand-file-name target)))
        (and (file-regular-p expanded)
             (file-readable-p expanded)
             expanded)))))

(defun lispm-desktop-choose-picture (file)
  "Cover the desktop with picture FILE, now and at every later start."
  (interactive (list (read-file-name (lispm-desktop-tr "Desktop picture: ") "~/Pictures/" nil t)))
  (customize-save-variable 'lispm-desktop-picture
                           (and (lispm-desktop-picture-file-p file)
                                (abbreviate-file-name file))))

(defun lispm-desktop-remove-picture ()
  "Show the desktop's colour without a picture, now and at every later start."
  (interactive)
  (customize-save-variable 'lispm-desktop-picture nil))

;;;; Drawing
;;
;; The desktop is one SVG the size of its window: its colour, the picture
;; over it, and its icons with their names; a click is matched against
;; where each icon was drawn.  An icon's SVG is nested in it as it is,
;; Emacs's own icon included, its namespaces carried along.

(defface lispm-desktop-label nil
  "Face of a desktop icon's name: the theme's text on its background."
  :group 'lispm-desktop-platinum)

(defface lispm-desktop-label-selected nil
  "Face of a selected desktop icon's name: inverted, as Mac OS 9's was."
  :group 'lispm-desktop-platinum)

(declare-function lispm-desktop-genera-listener-self-insert "lispm-desktop-genera" ())
(declare-function lispm-desktop-genera-listener-backspace "lispm-desktop-genera" ())
(declare-function lispm-desktop-genera-listener-kill-input "lispm-desktop-genera" ())
(declare-function lispm-desktop-genera-listener-abort "lispm-desktop-genera" ())
(declare-function lispm-desktop-genera-listener-yank "lispm-desktop-genera" (&optional text))
(declare-function lispm-desktop-genera-listener-complete "lispm-desktop-genera" ())
(declare-function lispm-desktop-genera-listener-history-previous "lispm-desktop-genera" ())
(declare-function lispm-desktop-genera-listener-history-next "lispm-desktop-genera" ())
(declare-function lispm-desktop-genera-insert-canvas "lispm-desktop-genera"
                  (image width height &optional cursor-xy))
(defvar lispm-desktop-genera--welcome-cursor-xy)

(defun lispm-desktop-self-insert ()
  "Type into `Dynamic Lisp Listener 1' when the desktop has no icons."
  (interactive)
  (when (and (null (lispm-desktop-icon-side))
             (fboundp 'lispm-desktop-genera-listener-self-insert))
    (call-interactively #'lispm-desktop-genera-listener-self-insert)))

(defun lispm-desktop-backspace ()
  "Delete a character in `Dynamic Lisp Listener 1' when the desktop has no icons."
  (interactive)
  (when (and (null (lispm-desktop-icon-side))
             (fboundp 'lispm-desktop-genera-listener-backspace))
    (call-interactively #'lispm-desktop-genera-listener-backspace)))

(defun lispm-desktop-kill-input ()
  "Clear the input line in `Dynamic Lisp Listener 1' when the desktop has no icons."
  (interactive)
  (when (and (null (lispm-desktop-icon-side))
             (fboundp 'lispm-desktop-genera-listener-kill-input))
    (call-interactively #'lispm-desktop-genera-listener-kill-input)))

(defun lispm-desktop-yank (&optional text)
  "Yank TEXT (or the top of the kill ring) into `Dynamic Lisp Listener 1'."
  (interactive)
  (when (and (null (lispm-desktop-icon-side))
             (fboundp 'lispm-desktop-genera-listener-yank))
    (lispm-desktop-genera-listener-yank text)))

(defun lispm-desktop-tab ()
  "Select the next desktop icon, or complete in `Dynamic Lisp Listener 1'."
  (interactive)
  (if (lispm-desktop-icon-side)
      (lispm-desktop-select-next)
    (when (fboundp 'lispm-desktop-genera-listener-complete)
      (call-interactively #'lispm-desktop-genera-listener-complete))))

(defvar lispm-desktop-mode-map
  (let ((map (make-sparse-keymap)))
    (set-keymap-parent map special-mode-map)
    (keymap-set map "<remap> <self-insert-command>" #'lispm-desktop-self-insert)
    (cl-loop for ch from 32 to 126 do
             (define-key map (vector ch) #'lispm-desktop-self-insert))
    (keymap-set map "DEL" #'lispm-desktop-backspace)
    (keymap-set map "<backspace>" #'lispm-desktop-backspace)
    (keymap-set map "C-u" #'lispm-desktop-kill-input)
    (keymap-set map "C-k" #'lispm-desktop-kill-input)
    (keymap-set map "C-y" #'lispm-desktop-yank)
    (keymap-set map "M-v" #'lispm-desktop-yank)
    (keymap-set map "s-v" #'lispm-desktop-yank)
    (keymap-set map "M-p" #'lispm-desktop-select-previous)
    (keymap-set map "M-n" #'lispm-desktop-select-next)
    (keymap-set map "<down-mouse-1>" #'lispm-desktop-mouse-select)
    (keymap-set map "<mouse-1>" #'ignore)
    (keymap-set map "<double-down-mouse-1>" #'ignore)
    (keymap-set map "<double-mouse-1>" #'lispm-desktop-mouse-open)
    (keymap-set map "<drag-mouse-1>" #'ignore)
    (keymap-set map "<down-mouse-3>" #'lispm-desktop-context-menu)
    (keymap-set map "<mouse-3>" #'ignore)
    (keymap-set map "<down>" #'lispm-desktop-select-next)
    (keymap-set map "<right>" #'lispm-desktop-select-next)
    (keymap-set map "C-n" #'lispm-desktop-select-next)
    (keymap-set map "C-f" #'lispm-desktop-select-next)
    (keymap-set map "TAB" #'lispm-desktop-tab)
    (keymap-set map "<tab>" #'lispm-desktop-tab)
    (keymap-set map "<up>" #'lispm-desktop-select-previous)
    (keymap-set map "<left>" #'lispm-desktop-select-previous)
    (keymap-set map "C-p" #'lispm-desktop-select-previous)
    (keymap-set map "C-b" #'lispm-desktop-select-previous)
    (keymap-set map "<backtab>" #'lispm-desktop-select-previous)
    (keymap-set map "RET" #'lispm-desktop-open)
    (keymap-set map "<return>" #'lispm-desktop-open)
    (keymap-set map "M-o" #'lispm-desktop-open)
    (keymap-set map "M-<down>" #'lispm-desktop-open)
    (keymap-set map "<escape>" #'lispm-desktop-deselect)
    (keymap-set map "C-g" #'lispm-desktop-deselect)
    (keymap-set map "M-DEL" #'lispm-desktop-remove-from-desktop)
    (keymap-set map "M-<backspace>" #'lispm-desktop-remove-from-desktop)
    ;; The icon selected moves with Meta added to the keys moving the
    ;; selection, as dragging it would.
    (keymap-set map "C-M-f" #'lispm-desktop-move-icon-right)
    (keymap-set map "C-M-b" #'lispm-desktop-move-icon-left)
    (keymap-set map "C-M-n" #'lispm-desktop-move-icon-down)
    (keymap-set map "C-M-p" #'lispm-desktop-move-icon-up)
    map)
  "Keymap of the desktop.")

(defun lispm-desktop--hex-color (color)
  "Return COLOR, any colour Emacs takes, written #RRGGBB, or nil if it is none.
SVG takes #RRGGBB, but not all Emacs takes: the #RRRRGGGGBBBB `read-color'
returns, rgb:R/G/B, or names such as \"dark slate blue\" and \"gray50\", which
SVG paints black.  A colour written in hex is read as written; a name is
resolved by a graphic display, else by the table of X's colour names, as a
text terminal shows names only roughly."
  (when-let* (((stringp color))
              (values (or (color-values-from-color-spec color)
                          (and (display-graphic-p) (color-values color))
                          (cdr (assoc (tty-color-canonicalize color) color-name-rgb-alist)))))
    (apply #'color-rgb-to-hex
           (append (mapcar (lambda (value) (/ value 65535.0)) values) '(2)))))

(defun lispm-desktop--color ()
  "Return the desktop's colour, written #RRGGBB as SVG takes it:
`lispm-desktop-color', or the theme's when that is unset or no colour."
  (or (lispm-desktop--hex-color lispm-desktop-color)
      (lispm-desktop--hex-color (lispm-ui-color :desktop))
      "#666699"))

(defun lispm-desktop--darken (svg)
  "Return SVG with every colour halved, as Mac OS 9 darkened a selected icon."
  (replace-regexp-in-string
   "#\\([[:xdigit:]]\\{6\\}\\)"
   (lambda (match)
     (apply #'format "#%02X%02X%02X"
            (mapcar (lambda (i) (/ (string-to-number (substring match i (+ i 2)) 16) 2))
                    '(1 3 5))))
   svg t t))

(defvar lispm-desktop--svg-icons (make-hash-table :test #'equal)
  "Icons ready to nest, by (FILE . SELECTED): (ROOT-ATTRIBUTES . CONTENT).
Kept by file, as another look draws an icon of the same name from
another.")

(defun lispm-desktop--icon-parts (name selected)
  "Return icon NAME, darkened when SELECTED, ready to nest in the desktop.
The value is (ATTRIBUTES . CONTENT): what its root element declares that
its content needs (its view box, namespaces, rendering) and the content."
  (let ((file (lispm-ui-icon-file name)))
    (if (not (and (stringp file) (file-readable-p file)))
        (cons "viewBox=\"0 0 32 32\"" "")
      (or (gethash (cons file selected) lispm-desktop--svg-icons)
          (puthash
           (cons file selected)
           (let* ((text (with-temp-buffer
                          (insert-file-contents file)
                          (buffer-string)))
                  (text (if selected (lispm-desktop--darken text) text))
                  (start (string-match "<svg\\b[^>]*>" text))
                  (root (match-string 0 text))
                  (end (string-match "</svg>[[:space:]]*\\'" text))
                  (box (if (string-match "viewBox=\"\\([^\"]*\\)\"" root)
                           (match-string 1 root)
                         (format "0 0 %s %s"
                                 (if (string-match "width=\"\\([0-9.]+\\)" root) (match-string 1 root) 32)
                                 (if (string-match "height=\"\\([0-9.]+\\)" root) (match-string 1 root) 32)))))
             (cons (concat (format "viewBox=\"%s\"" box)
                           (let ((pos 0) (kept ""))
                             (while (string-match "\\(xmlns:[A-Za-z]+\\|shape-rendering\\)=\"[^\"]*\"" root pos)
                               (setq kept (concat kept " " (match-string 0 root))
                                     pos (match-end 0)))
                             kept))
                   (substring text (+ start (length root)) end)))
           lispm-desktop--svg-icons)))))

(defun lispm-desktop--nest (name selected x y &optional size)
  "Return icon NAME, darkened when SELECTED, as SVG standing at X, Y.
SIZE defaults to `lispm-desktop-icon-size'."
  (let ((s (or size lispm-desktop-icon-size)))
    (pcase-let ((`(,attributes . ,content) (lispm-desktop--icon-parts name selected)))
      (format "<svg x=\"%d\" y=\"%d\" width=\"%d\" height=\"%d\" %s>%s</svg>"
              x y s s attributes content))))

(defvar-local lispm-desktop--selected nil
  "Key of the selected desktop icon, or nil.")

(defvar-local lispm-desktop--hits nil
  "Where each icon and its name were drawn: (KEY LEFT TOP RIGHT BOTTOM).")

(defun lispm-desktop--alias-app-p (app)
  "Return non-nil when APP, a key of `lispm-desktop-apps', is an application
an alias can stand for: one that opens, with a large icon to draw the
alias with, as the Applications folder lists one, see
`lispm-desktop-apps-large-icon'.  Whether it shows in the Application
menu, its :visible, does not matter: the LispM Guide is listed there only
while it is open."
  (and (functionp (plist-get (alist-get app lispm-desktop-apps) :activate))
       (lispm-desktop-apps-large-icon app)))

(defun lispm-desktop--alias-items ()
  "Return the aliases standing on the desktop, as `lispm-desktop-items'
holds icons: those of `lispm-desktop-aliases' whose application is one,
see `lispm-desktop--alias-app-p', no icon of the desktop's own standing
for it."
  (seq-keep (lambda (app)
              (when-let* (((not (assq app lispm-desktop-items)))
                          ((lispm-desktop--alias-app-p app))
                          (icon (lispm-desktop-apps-large-icon app)))
                (list app :alias app :icon icon
                      :command (lambda () (interactive) (lispm-desktop-apps-activate app)))))
            lispm-desktop-aliases))

(defun lispm-desktop--items ()
  "Return the desktop's icons that show, see `lispm-desktop-items', the
aliases after its own, the Trash last."
  (let ((items (seq-filter (lambda (item)
                             (let ((visible (plist-get (cdr item) :visible)))
                               (or (not visible) (funcall visible))))
                           lispm-desktop-items)))
    (append (seq-remove (lambda (item) (plist-get (cdr item) :bottom)) items)
            (lispm-desktop--alias-items)
            (seq-filter (lambda (item) (plist-get (cdr item) :bottom)) items))))

(defun lispm-desktop--item (key)
  "Return the properties of the desktop icon KEY that shows, or nil."
  (cdr (assq key (lispm-desktop--items))))

(defun lispm-desktop--item-icon (spec)
  "Return the icon of the desktop item whose properties are SPEC."
  (if-let* ((function (plist-get spec :icon-function)))
      (funcall function)
    (plist-get spec :icon)))

(defun lispm-desktop-entry-items (&optional include-trash)
  "Return menu items for the desktop's visible entrypoints, `lispm-desktop-items'
and `lispm-desktop-aliases'; omit bottom items such as Trash unless
INCLUDE-TRASH is non-nil."
  (seq-keep (lambda (item)
              (when (or include-trash (not (plist-get (cdr item) :bottom)))
                (list :label (lispm-desktop--item-label (cdr item))
                      :action (plist-get (cdr item) :command)
                      :key-id (car item))))
            (lispm-desktop--items)))

(defun lispm-desktop--escape (text)
  "Return TEXT escaped for SVG."
  (replace-regexp-in-string
   "[&<>\"]" (lambda (char) (pcase char ("&" "&amp;") ("<" "&lt;") (">" "&gt;") (_ "&quot;")))
   text t t))

(defun lispm-desktop--font ()
  "Return the names' font as (FAMILY SIZE ASCENT), sizes in pixels."
  (let* ((font (ignore-errors (face-font 'lispm-ui-list)))
         (info (and font (ignore-errors (font-info font))))
         (family (face-attribute 'lispm-ui-list :family nil t)))
    (list (if (stringp family) family "Geneva")
          (if info (aref info 2) 12)
          (if info (aref info 8) 10))))

(defvar lispm-desktop--picture-sizes (make-hash-table :test #'equal)
  "Sizes of pictures by file and modification time: (WIDTH . HEIGHT).")

(defun lispm-desktop--picture-size (file)
  "Return the size in pixels of picture FILE, as (WIDTH . HEIGHT)."
  (let ((key (cons file (file-attribute-modification-time (file-attributes file)))))
    (or (gethash key lispm-desktop--picture-sizes)
        (puthash key (or (ignore-errors (image-size (create-image file nil nil :scale 1) t))
                         '(256 . 256))
                 lispm-desktop--picture-sizes))))

;; A picture is drawn by the SVG renderer, which reads the whole file each
;; time the desktop is drawn: a photograph many times the desktop's size
;; makes every click slow, and a drag slower still.  So the desktop is
;; drawn from a copy scaled to it, made once in the background by the
;; system's own tool (sips on macOS, ImageMagick elsewhere); until it is
;; made, and where no tool is found, the picture itself is drawn.

(defvar lispm-desktop--scaled nil
  "The picture's copy scaled to the desktop: (FILE TIME WIDTH HEIGHT COPY).")

(defvar lispm-desktop--scaling nil
  "Non-nil while the picture is being scaled in the background.")

(defun lispm-desktop--scale-command (file copy width height)
  "Return the command scaling picture FILE to WIDTH by HEIGHT pixels into
COPY, or nil when no tool for it is installed."
  (let ((size (format "%dx%d!" width height)))
    (cond ((executable-find "sips")
           (list "sips" "-s" "format" "jpeg" "-s" "formatOptions" "90"
                 "-z" (number-to-string height) (number-to-string width) file "--out" copy))
          ((executable-find "magick") (list "magick" file "-resize" size "-quality" "90" copy))
          ((executable-find "convert") (list "convert" file "-resize" size "-quality" "90" copy)))))

(defun lispm-desktop--scale-picture (file time width height)
  "Start scaling picture FILE of modification TIME to WIDTH by HEIGHT pixels,
in the background; the desktop is drawn again from the copy once made."
  (let* ((directory (file-name-as-directory (locate-user-emacs-file "lispm-desktop-surface")))
         (copy (expand-file-name (format "picture-%s.jpg"
                                         (md5 (format "%s %S %d %d" file time width height)))
                                 directory))
         (command (lispm-desktop--scale-command file copy width height)))
    (when (and command (not lispm-desktop--scaling))
      (make-directory directory t)
      (setq lispm-desktop--scaling t)
      (lispm-exec
       (car command) (cdr command)
       (lambda (exit _output _errors)
         (setq lispm-desktop--scaling nil)
         (when (and (eql exit 0) (file-readable-p copy))
           ;; Only the copy now drawn is kept.
           (dolist (old (directory-files directory t "\\`picture-.*\\.jpg\\'"))
             (unless (equal old copy)
               (ignore-errors (delete-file old))))
           (setq lispm-desktop--scaled (list file time width height copy))
           (when (get-buffer lispm-desktop-buffer-name)
             (lispm-desktop--render))))))))

(defvar lispm-desktop--picture-position nil
  "How the picture being drawn covers the desktop, while it is not placed
by `lispm-desktop-picture-position', as a look's own picture is not.
Bound rather than that setting, whose watcher draws the desktop again.")

(defun lispm-desktop--picture-in-use ()
  "Return the picture covering the desktop as (FILE . POSITION), or nil:
`lispm-desktop-picture' as `lispm-desktop-picture-position' places it,
else the look's own :picture filling the desktop, see
`lispm-ui-look-define'."
  (cond ((when-let* ((file (lispm-desktop-picture-file-p)))
           (cons file lispm-desktop-picture-position)))
        ((when-let* ((own (lispm-ui-look-get :picture))
                     (file (lispm-desktop-picture-file-p
                            (expand-file-name own lispm-desktop-directory))))
           (cons file 'fill)))))

(defun lispm-desktop--picture-file (width height &optional file)
  "Return the picture file to draw a WIDTH by HEIGHT desktop from: a copy of
picture FILE, by default `lispm-desktop-picture', scaled to it, when
made, else the picture itself.  Only a picture filling the desktop or
fitted to it is scaled, to the display's pixels; a copy too small is
made again, larger."
  (let* ((file (or file (lispm-desktop-picture-file-p)))
         (time (file-attribute-modification-time (file-attributes file))))
    (pcase-let* ((`(,picture-width . ,picture-height) (lispm-desktop--picture-size file))
                 (density (if (fboundp 'frame-scale-factor) (frame-scale-factor) 1))
                 (position (or lispm-desktop--picture-position lispm-desktop-picture-position))
                 (factor (* density (funcall (if (eq position 'fit) #'min #'max)
                                             (/ width (float picture-width))
                                             (/ height (float picture-height)))))
                 (wanted-width (ceiling (* picture-width factor)))
                 (wanted-height (ceiling (* picture-height factor))))
      (cond ((or (not (memq position '(fill fit)))
                 (>= factor 0.9))
             file)
            ((pcase lispm-desktop--scaled
               (`(,(pred (equal file)) ,(pred (equal time)) ,copy-width ,copy-height ,copy)
                (and (>= copy-width wanted-width) (>= copy-height wanted-height)
                     (file-readable-p copy) copy))))
            (t (lispm-desktop--scale-picture file time wanted-width wanted-height)
               file)))))

(defun lispm-desktop--picture (width height &optional file)
  "Return the SVG laying a picture over WIDTH by HEIGHT, or nil: FILE, by
default `lispm-desktop-picture'.  The picture is named relative to its own
folder, the desktop image's base."
  (when-let* ((file (lispm-desktop-picture-file-p file)))
    (let ((href (lispm-desktop--escape (url-hexify-string (file-name-nondirectory file)))))
      (pcase (or lispm-desktop--picture-position lispm-desktop-picture-position)
        ('center
         (pcase-let ((`(,w . ,h) (lispm-desktop--picture-size file)))
           (format "<image href=\"%s\" xlink:href=\"%s\" x=\"%d\" y=\"%d\" width=\"%d\" height=\"%d\"/>"
                   href href (/ (- width w) 2) (/ (- height h) 2) w h)))
        ('tile
         (pcase-let ((`(,w . ,h) (lispm-desktop--picture-size file)))
           (concat (format "<defs><pattern id=\"lispm-desktop-tile\" width=\"%d\" height=\"%d\" patternUnits=\"userSpaceOnUse\">" w h)
                   (format "<image href=\"%s\" xlink:href=\"%s\" width=\"%d\" height=\"%d\"/>" href href w h)
                   "</pattern></defs>"
                   (format "<rect width=\"%d\" height=\"%d\" fill=\"url(#lispm-desktop-tile)\"/>" width height))))
        (position
         (format "<image href=\"%s\" xlink:href=\"%s\" width=\"%d\" height=\"%d\" preserveAspectRatio=\"xMidYMid %s\"/>"
                 href href width height (if (eq position 'fit) "meet" "slice")))))))

(defvar-local lispm-desktop--image nil
  "The desktop's image as last drawn.")

(defun lispm-desktop--cell-size ()
  "Return the size of an icon's cell, its name included: (WIDTH . HEIGHT)."
  (pcase-let ((`(,_ ,size ,_) (lispm-desktop--font)))
    (cons lispm-desktop-column (+ lispm-desktop-icon-size 4 size 4))))

(defun lispm-desktop--place-xy (place width height)
  "Return where PLACE puts a cell on a desktop WIDTH by HEIGHT: (X . Y),
its top left corner, kept whole on the desktop."
  (pcase-let ((`(,cell-width . ,cell-height) (lispm-desktop--cell-size)))
    (cons (max 0 (min (- width cell-width)
                      (if-let* ((right (plist-get place :right)))
                          (- width right cell-width)
                        (or (plist-get place :left) 0))))
          (max 0 (min (- height cell-height)
                      (if-let* ((bottom (plist-get place :bottom)))
                          (- height bottom cell-height)
                        (or (plist-get place :top) 0)))))))

(defun lispm-desktop--xy-place (x y width height)
  "Return the place of a cell at X, Y on a desktop WIDTH by HEIGHT, measured
from the edges nearest it."
  (pcase-let ((`(,cell-width . ,cell-height) (lispm-desktop--cell-size)))
    (append (if (> (+ x (/ cell-width 2)) (/ width 2))
                (list :right (- width x cell-width))
              (list :left x))
            (if (> (+ y (/ cell-height 2)) (/ height 2))
                (list :bottom (- height y cell-height))
              (list :top y)))))

(defun lispm-desktop--rows (height)
  "Return how many cells a column holds on a desktop HEIGHT pixels high,
between its margins: at least one."
  (pcase-let ((`(,_ . ,cell-height) (lispm-desktop--cell-size)))
    (max 1 (/ (+ (- height (* 2 lispm-desktop-margin)) lispm-desktop-gap)
              (+ cell-height lispm-desktop-gap)))))

(cl-defgeneric lispm-desktop-icon-side ()
  "Return the horizontal edge unplaced desktop icons line up along:
`:right' on Mac OS 9, `:left' on PC, or nil when the look has no desktop
icons (as on Symbolics Open Genera).
Configured by `:icon-side' in `lispm-ui-look-define' (by default `:right')."
  (lispm-desktop-look-property :icon-side :right))

(defun lispm-desktop--column-place (index bottom &optional rows)
  "Return the place of the INDEXth cell of the column, counted up from the
bottom corner when BOTTOM, else down from the top.  Past ROWS cells, as
many as the desktop's height holds, see `lispm-desktop--rows', the cells
go on in the next column inward from `lispm-desktop-icon-side'."
  (pcase-let ((`(,_ . ,cell-height) (lispm-desktop--cell-size))
              (rows (or rows most-positive-fixnum)))
    (list (lispm-desktop-icon-side)
          (+ lispm-desktop-margin (* (/ index rows) lispm-desktop-column))
          (if bottom :bottom :top)
          (+ lispm-desktop-margin (* (% index rows) (+ cell-height lispm-desktop-gap))))))

(defun lispm-desktop--cell-free-p (xy taken &optional gap)
  "Return non-nil when a cell at XY, (X . Y), overlaps none of the cells at
TAKEN, a list of (X Y), nor comes within GAP pixels, by default none, of
one above or below it."
  (pcase-let ((`(,cell-width . ,cell-height) (lispm-desktop--cell-size)))
    (seq-every-p (pcase-lambda (`(,x ,y))
                   (or (>= (abs (- x (car xy))) cell-width)
                       (>= (abs (- y (cdr xy))) (+ cell-height (or gap 0)))))
                 taken)))

(defun lispm-desktop--layout (width height)
  "Return where each icon stands on a desktop WIDTH by HEIGHT:
\((ITEM X Y) ...), X and Y its cell's top left corner.  An icon put
somewhere stands there, see `lispm-desktop-icon-places'; the others take the
first cells of the column no icon covers or crowds, those of the bottom
corner first, so that a column running down to them goes on to the
left rather than closer to them than the column's own gap.
When `lispm-desktop-icon-side' is nil (as on Open Genera), return nil."
  (when (lispm-desktop-icon-side)
    (let* ((items (lispm-desktop--items))
           (placed (seq-keep (lambda (item)
                               (when-let* ((place (alist-get (car item) lispm-desktop-icon-places)))
                                 (let ((xy (lispm-desktop--place-xy place width height)))
                                   (list item (car xy) (cdr xy)))))
                             items))
           (taken (mapcar #'cdr placed))
           (rows (lispm-desktop--rows height))
           (indices (list 0 0))
           (top (seq-remove (lambda (item) (plist-get (cdr item) :bottom)) items))
           ;; The bottom corner fills from the last icon up.
           (bottom (reverse (seq-filter (lambda (item) (plist-get (cdr item) :bottom)) items)))
           (spots nil))
      (cl-flet ((free-p (xy) (lispm-desktop--cell-free-p xy taken lispm-desktop-gap)))
        (dolist (item (append bottom top))
          (unless (assq item placed)
            (let* ((at-bottom (plist-get (cdr item) :bottom))
                   (slot (if at-bottom 1 0))
                   (xy nil))
              (while (progn
                       (setq xy (lispm-desktop--place-xy
                                 (lispm-desktop--column-place (nth slot indices) at-bottom rows)
                                 width height))
                       (cl-incf (nth slot indices))
                       (and (not (free-p xy)) (< (nth slot indices) 64))))
              (push (list (car xy) (cdr xy)) taken)
              (push (list item (car xy) (cdr xy)) spots))))
        (append placed (seq-keep (lambda (item) (assq item spots)) (append top bottom)))))))

(defun lispm-desktop--label-center (spec x)
  "Return where the name of the icon SPEC, its cell's left at X, is
centred: under the icon, unless SPEC's :label-center moved it, as for a
name too wide to stand whole there, see `lispm-desktop--svg'."
  (or (plist-get spec :label-center) (+ x (/ lispm-desktop-column 2))))

(defun lispm-desktop--label-style (spec)
  "Return the SVG attributes setting the name of the icon SPEC in its own
style: an alias's in italics, as Mac OS 9 set an alias's name; else none."
  (if (plist-get spec :alias) " font-style=\"italic\"" ""))

(defun lispm-desktop--icon-label (spec x y label-width family size ascent ground ink)
  "Return SVG of the name of the icon SPEC, its cell's top left at X, Y, in
INK on a GROUND rectangle, or on none when GROUND is nil.  LABEL-WIDTH,
FAMILY, SIZE and ASCENT measure and set it, centred as
`lispm-desktop--label-center' says, see `lispm-desktop--draw-icon'."
  (let* ((label-center (lispm-desktop--label-center spec x))
         (label-top (+ y lispm-desktop-icon-size 4)))
    (concat
     (when ground
       (format "<rect x=\"%d\" y=\"%d\" width=\"%d\" height=\"%d\" fill=\"%s\"/>"
               (- label-center (/ label-width 2)) label-top label-width (+ size 4) ground))
     (format "<text x=\"%d\" y=\"%d\" font-family=\"%s\" font-size=\"%d\" text-anchor=\"middle\" fill=\"%s\"%s>%s</text>"
             label-center (+ label-top 2 ascent) (lispm-desktop--escape family) size ink
             (lispm-desktop--label-style spec) (lispm-desktop--escape (plist-get spec :label))))))

(cl-defgeneric lispm-desktop--draw-icon (spec x y selected label-width family size ascent)
  "Return SVG of the icon SPEC with its name, its cell's top left at X, Y,
darkened and its name inverted when SELECTED.  SPEC's :label is the name
as shown, in the language LispM speaks.  LABEL-WIDTH, FAMILY, SIZE and
ASCENT measure and set its name, centred as `lispm-desktop--label-center'
says; see `lispm-desktop--icon-label'."
  (let ((text (or (lispm-ui-color :text) "#000000"))
        (content (or (lispm-ui-color :content) "#FFFFFF")))
    (concat
     (lispm-desktop--nest (lispm-desktop--item-icon spec) selected
                          (- (+ x (/ lispm-desktop-column 2)) (/ lispm-desktop-icon-size 2)) y)
     (lispm-desktop--icon-label spec x y label-width family size ascent
                                (if selected text content) (if selected content text)))))

(defun lispm-desktop--coach-mark (width height origin)
  "Return SVG text of the coach mark, when it circles something on a
desktop WIDTH by HEIGHT pixels whose top left is at ORIGIN, (X . Y) on
its screen; else the empty string.  It circles (icon . KEY), the icon
KEY and its name, or (area . FUNCTION), the rectangle FUNCTION returns,
\(X Y WIDTH HEIGHT) on the screen counted as a child frame's position
is, or nil for none, as a window's: the mark lies on the desktop, under
whatever is over it.  The loop is kept within the desktop, flattened
where it would leave it.  See lispm-desktop-platinum-coach.el."
  (pcase (pcase lispm-desktop-platinum-coach-mark
           (`(icon . ,key)
            (pcase (assq key lispm-desktop--hits)
              (`(,_ ,left ,top ,right ,bottom) (list left top (- right left) (- bottom top)))))
           (`(area . ,function)
            (pcase (funcall function)
              (`(,x ,y ,w ,h) (list (- x (car origin)) (- y (cdr origin)) w h)))))
    (`(,x ,y ,w ,h)
     (pcase-let* ((pen 3)
                  (`(,left ,top ,box-width ,box-height)
                   (lispm-desktop-platinum-coach-mark-box x y w h 4))
                  ;; The pen and the loop's spread past the box.
                  (edge (+ pen 1))
                  (right (min (- width edge) (+ left box-width)))
                  (bottom (min (- height edge) (+ top box-height)))
                  (left (max edge left))
                  (top (max edge top)))
       (if (and (> right left) (> bottom top))
           (lispm-desktop-platinum-coach-mark-element left top (- right left) (- bottom top) pen)
         "")))
    (_ "")))

(defun lispm-desktop--svg (width height &optional picture origin)
  "Return the desktop drawn WIDTH by HEIGHT pixels, as SVG text, PICTURE
over it, by default `lispm-desktop-picture'.  Icons stand where
`lispm-desktop--layout' puts them; where each went is kept in
`lispm-desktop--hits'.  The coach mark goes over them, see
`lispm-desktop--coach-mark', the desktop's top left at ORIGIN, by
default 0, 0."
  (pcase-let* ((`(,family ,size ,ascent) (lispm-desktop--font))
               (parts nil))
    (setq lispm-desktop--hits nil)
    (pcase-dolist (`((,key . ,spec) ,x ,y) (lispm-desktop--layout width height))
      (let* ((label (lispm-desktop--item-label spec))
             (label-width (+ 8 (string-pixel-width
                                (propertize label 'face 'lispm-ui-list))))
             (center (+ x (/ lispm-desktop-column 2)))
             ;; A name wider than its column, as in a longer language,
             ;; is kept whole on the desktop.
             (label-center (max (+ 2 (/ label-width 2))
                                (min (- width 2 (/ label-width 2)) center)))
             (spec (plist-put (plist-put (copy-sequence spec) :label label) :label-center label-center)))
        (push (list key
                    (min (- center (/ lispm-desktop-icon-size 2)) (- label-center (/ label-width 2)))
                    y
                    (max (+ center (/ lispm-desktop-icon-size 2)) (+ label-center (/ label-width 2)))
                    (+ y lispm-desktop-icon-size 4 size 4))
              lispm-desktop--hits)
        (push (lispm-desktop--draw-icon spec x y (eq key lispm-desktop--selected)
                                        label-width family size ascent)
              parts)))
    (concat
     (format "<svg xmlns=\"http://www.w3.org/2000/svg\" xmlns:xlink=\"http://www.w3.org/1999/xlink\" width=\"%d\" height=\"%d\" viewBox=\"0 0 %d %d\">"
             width height width height)
     (lispm-desktop--background width height picture)
     (apply #'concat (reverse parts))
     (lispm-desktop--coach-mark width height (or origin '(0 . 0)))
     "</svg>")))

(cl-defgeneric lispm-desktop--background (width height &optional picture)
  "Return SVG of the desktop's colour, PICTURE over it, WIDTH by HEIGHT."
  (concat (format "<rect width=\"%d\" height=\"%d\" fill=\"%s\"/>" width height (lispm-desktop--color))
          (or (lispm-desktop--picture width height picture) "")))

(defun lispm-desktop--copy-svgs (icon label)
  "Return the dragged copy of ICON over LABEL as two SVGs, (ICON . NAME):
the icon alone, and its name as a selected icon shows it, inverted.  Mac
OS 9's Drag Manager dragged an image of the two, translucent, without
the desktop between them."
  (pcase-let* ((`(,family ,size ,ascent) (lispm-desktop--font))
               (label-width (+ 8 (string-pixel-width (propertize label 'face 'lispm-ui-list))))
               (label-height (+ size 4))
               (s lispm-desktop-icon-size))
    (cons
     (format "<svg xmlns=\"http://www.w3.org/2000/svg\" xmlns:xlink=\"http://www.w3.org/1999/xlink\" width=\"%d\" height=\"%d\" viewBox=\"0 0 %d %d\">%s</svg>"
             s s s s (lispm-desktop--nest icon nil 0 0))
     (concat
      (format "<svg xmlns=\"http://www.w3.org/2000/svg\" width=\"%d\" height=\"%d\" viewBox=\"0 0 %d %d\">"
              label-width label-height label-width label-height)
      (format "<rect width=\"%d\" height=\"%d\" fill=\"%s\"/>" label-width label-height
              (or (lispm-ui-color :text) "#000000"))
      (format "<text x=\"%d\" y=\"%d\" font-family=\"%s\" font-size=\"%d\" text-anchor=\"middle\" fill=\"%s\">%s</text>"
              (/ label-width 2) (+ 2 ascent) (lispm-desktop--escape family) size
              (or (lispm-ui-color :content) "#FFFFFF") (lispm-desktop--escape label))
      "</svg>"))))

(defconst lispm-desktop-text-icon-size 16
  "Size in pixels the desktop's icons are drawn at on a text terminal, 2 by
4 pixels a cell; see `lispm-desktop--text-desktop'.  It is a whole part
of the icons' own sizes, so that none smears; smaller, they could no
longer be told apart.")

(cl-defgeneric lispm-desktop--text-desktop (width height &optional image)
  "Return the desktop as text WIDTH cells by HEIGHT lines, where images
cannot be shown, as on a text terminal.  Its icons are drawn in block
characters, see `lispm-ui-icon-picture', each over
its name: down the right edge from under the menu bar, on in a column to
the left where they run out of room, the Trash in the bottom corner; the
one selected darkened, its name inverted, as Mac OS 9 drew it.  They
are drawn `lispm-desktop-text-icon-size' pixels a side, in as many
columns as they need; on a terminal too small for that, as a character
each, see `lispm-ui-icon'.  Every cell of an icon and its
name carries its key as its `lispm-desktop-item' property, for the
mouse.
IMAGE, where given, is called with each icon drawn at that size, as
\(KEY NAME SELECTED LINE COLUMN COLUMNS ROWS): where it returns non-nil,
the terminal shows the icon NAME as an image COLUMNS by ROWS cells from
LINE, COLUMN, see `lispm-desktop-tty-images-show', and its cells are
left blank, for the image to lie on."
  (let* ((items (and (lispm-desktop-icon-side) (lispm-desktop--items)))
         (labels (mapcar (lambda (item) (concat " " (lispm-desktop--item-label (cdr item)) " ")) items))
         (picture-size (lispm-ui-text-size lispm-desktop-text-icon-size))
         (column (+ 2 (apply #'max (car picture-size) (or (mapcar #'string-width labels) '(0)))))
         (size (let ((rows (/ (1- height) (+ (cdr picture-size) 2))))
                 (and (> rows 0)
                      (<= (* column (ceiling (max 1 (length items)) (float rows))) (- width 2))
                      lispm-desktop-text-icon-size)))
         (lines (if size (cdr picture-size) 1))
         (per (+ lines 2))
         (bottoms (seq-filter (lambda (item) (plist-get (cdr item) :bottom)) items))
         ;; The bottom corner fills from the last line up.
         (bottom-top (- height 1 (* per (length bottoms))))
         (pieces nil))
    (cl-flet ((place (item label row slot)
                (let* ((left (if (eq (lispm-desktop-icon-side) :left)
                                 (+ 1 (* slot column))
                               (- width 2 (* (1+ slot) column))))
                       (selected (eq (car item) lispm-desktop--selected))
                       (icon (lispm-desktop--item-icon (cdr item)))
                       (picture (cond
                                 ((and size image
                                       (funcall image (car item) icon selected row
                                                (+ left (/ (- column (car picture-size)) 2))
                                                (car picture-size) lines))
                                  (make-list lines (make-string (car picture-size) ?\s)))
                                 ((and size (lispm-ui-icon-picture icon size selected
                                                                   (lispm-desktop--color))))
                                 (t (list (substring-no-properties (lispm-ui-icon icon))))))
                       (properties (list 'lispm-desktop-item (car item)
                                         'help-echo (lispm-desktop--item-help (cdr item)))))
                  (seq-do-indexed
                   (lambda (line index)
                     (push (list (+ row index (- lines (length picture)))
                                 (+ left (/ (- column (string-width line)) 2))
                                 (apply #'propertize line properties))
                           pieces))
                   picture)
                  (push (list (+ row lines) (+ left (max 0 (/ (- column (string-width label)) 2)))
                              (apply #'propertize label
                                     'face (let ((face (if selected 'lispm-desktop-label-selected
                                                         'lispm-desktop-label)))
                                             (if (plist-get (cdr item) :alias) (list 'italic face) face))
                                     properties))
                        pieces))))
      (let ((row 1) (slot 0) (bottom-row (1+ bottom-top)))
        (seq-mapn (lambda (item label)
                    (if (plist-get (cdr item) :bottom)
                        (progn (place item label bottom-row 0)
                               (setq bottom-row (+ bottom-row per)))
                      ;; A column runs down to the bottom corner's icons, or
                      ;; the screen's bottom.
                      (when (> (+ row per -1) (if (= slot 0) bottom-top (1- height)))
                        (setq slot (1+ slot) row 1))
                      (place item label row slot)
                      (setq row (+ row per))))
                  items labels)))
    ;; A text terminal keeps a window's last column for a long line's sign.
    (mapconcat #'identity (lispm-ui-text-compose (1- width) height pieces) "\n")))

(defvar lispm-desktop-render-debounce 0.03
  "Seconds to coalesce desktop surface renders during interactive resize.")

(defvar lispm-desktop--render-timer nil
  "Pending coalescing timer for `lispm-desktop--on-window-change'.")

(defvar-local lispm-desktop--render-key nil
  "Last desktop state key rendered in this buffer.")

(defun lispm-desktop--compute-render-key (window)
  "Return comparable key for the rendered state of desktop WINDOW, or nil."
  (when (and (window-live-p window)
             (not (and (consp lispm-desktop-platinum-coach-mark)
                       (eq (car lispm-desktop-platinum-coach-mark) 'area)))
             (lispm-desktop-icon-side))
    (let ((width (window-body-width window t))
          (height (1- (window-body-height window t)))
          (edges (and (display-images-p) (window-inside-pixel-edges window))))
      (list width height
            (and edges (cons (car edges) (cadr edges)))
            (display-images-p)
            lispm-ui-palette-generation
            lispm-desktop-look
            lispm-desktop-color
            (and (display-images-p) (lispm-desktop--picture-in-use))
            lispm-desktop--selected
            lispm-desktop--trash-full
            lispm-desktop-platinum-coach-mark
            lispm-desktop-aliases
            lispm-desktop-icon-places
            (lispm-desktop-icon-side)
            (lispm-desktop--browser-p)
            lispm-desktop-items))))

(defun lispm-desktop--render (&optional window)
  "Draw the desktop for WINDOW, by default the window showing it.
Where images cannot be shown, it is drawn in text, see
`lispm-desktop--text-desktop'."
  (when (timerp lispm-desktop--render-timer)
    (cancel-timer lispm-desktop--render-timer)
    (setq lispm-desktop--render-timer nil))
  (let ((buffer (lispm-desktop-buffer)))
    (when-let* ((window (or window (get-buffer-window buffer t))))
      (with-current-buffer buffer
        (let ((inhibit-read-only t)
              (width (window-body-width window t))
              (height (1- (window-body-height window t)))
              (cursor-pt nil))
          (setq-local lispm-desktop-genera--welcome-cursor-xy nil
                      lispm-desktop--drawn-coach-mark lispm-desktop-platinum-coach-mark)
          (erase-buffer)
          (if (display-images-p)
              (let* ((in-use (lispm-desktop--picture-in-use))
                     (lispm-desktop--picture-position (cdr in-use))
                     (picture (and in-use (lispm-desktop--picture-file width height (car in-use))))
                     (origin (window-inside-pixel-edges window))
                     (image (apply #'create-image (lispm-desktop--svg width height picture
                                                                      (cons (car origin) (cadr origin)))
                                   'svg t
                                   :scale 1 :ascent 100
                                   (when picture (list :base-uri picture)))))
                (setq cursor-pt
                      (if (fboundp 'lispm-desktop-genera-insert-canvas)
                          (lispm-desktop-genera-insert-canvas
                           image width height
                           (bound-and-true-p lispm-desktop-genera--welcome-cursor-xy))
                        (insert (propertize " " 'display image 'pointer 'arrow))
                        (point-min)))
                ;; Each drawing is a new image as large as the window; the
                ;; last one is let go at once, or a drag would heap them up.
                ;; It is let go from the desktop's frame, which Emacs then
                ;; draws anew: the new image may take the last one's place
                ;; in the image cache, and so look the same to redisplay.
                ;; From every frame, the frame drawn anew would be the
                ;; first that shares the cache, not the desktop's.
                (when lispm-desktop--image
                  (image-flush lispm-desktop--image (window-frame window)))
                (setq lispm-desktop--image image))
            ;; Icons as images where the terminal shows them.
            (let ((icons nil))
              (insert (lispm-desktop--text-desktop
                       width height (and (lispm-desktop-tty-images-p)
                                         (lambda (&rest icon) (push icon icons) t))))
              (lispm-desktop-tty-images-show window icons)))
          (setq lispm-desktop--render-key (lispm-desktop--compute-render-key window))
          (let ((pt (or cursor-pt (point-min))))
            (goto-char pt)
            (set-window-start window (point-min) t)
            (set-window-point window pt)
            (set-window-hscroll window 0)))))))

(defun lispm-desktop--on-window-change (&optional window-or-frame)
  "Coalesce desktop renders triggered by WINDOW-OR-FRAME size or buffer changes."
  (let* ((buf (lispm-desktop-buffer))
         (win (if (and (windowp window-or-frame)
                       (eq (window-buffer window-or-frame) buf))
                  window-or-frame
                (get-buffer-window buf t))))
    (when (window-live-p win)
      (with-current-buffer buf
        (let ((key (lispm-desktop--compute-render-key win)))
          (unless (and (> (buffer-size) 0) key (equal key lispm-desktop--render-key))
            (if (and (not noninteractive) (> (buffer-size) 0) (> lispm-desktop-render-debounce 0))
                (progn
                  (when (timerp lispm-desktop--render-timer)
                    (cancel-timer lispm-desktop--render-timer))
                  (setq lispm-desktop--render-timer
                        (run-at-time lispm-desktop-render-debounce nil
                                     (lambda ()
                                       (setq lispm-desktop--render-timer nil)
                                       (when (window-live-p win)
                                         (lispm-desktop--render win))))))
              (lispm-desktop--render win))))))))

;;;; Selecting and opening

(defun lispm-desktop--select (key)
  "Select the desktop icon KEY, or none when KEY is nil, and redraw."
  (with-current-buffer (lispm-desktop-buffer)
    (unless (eq key lispm-desktop--selected)
      (setq lispm-desktop--selected key)
      (lispm-desktop--render))))

(defun lispm-desktop--key-at (x y)
  "Return the key of the desktop icon drawn at X, Y, or nil."
  (lispm-ui-modal-hit (mapcar (pcase-lambda (`(,key ,left ,top ,right ,bottom))
                                     (list key left top (- right left) (- bottom top)))
                                   (buffer-local-value 'lispm-desktop--hits (lispm-desktop-buffer)))
                           x y))

(defun lispm-desktop--item-at (event)
  "Return the key of the desktop icon mouse EVENT is over, or nil.
The desktop drawn in text names it in the text clicked."
  (let ((position (event-start event)))
    (or (when-let* ((point (posn-point position))
                    (buffer (and (windowp (posn-window position))
                                 (window-buffer (posn-window position)))))
          (get-text-property point 'lispm-desktop-item buffer))
        (when-let* ((xy (posn-object-x-y position)))
          (let* ((point (posn-point position))
                 (buffer (and (windowp (posn-window position))
                              (window-buffer (posn-window position))))
                 (off (and point (bufferp buffer)
                           (get-text-property point 'lispm-desktop-slice-offset buffer))))
            (lispm-desktop--key-at (+ (car xy) (or (car-safe off) 0))
                                   (+ (cdr xy) (or (cdr-safe off) 0))))))))

(defvar lispm-desktop--last-click nil
  "The last icon clicked without being dragged: (KEY TIME (X . Y)).")

(defconst lispm-desktop-double-click-fuzz 8
  "Pixels a double click's second press may stray from its first.")

(defun lispm-desktop--second-click-p (key press)
  "Return non-nil when a press at PRESS on icon KEY is a double click's
second: the same icon clicked, not dragged, close by and within
`double-click-time'.  Emacs tells a double click itself, but not once a
first click that moved a little was taken for a drag."
  (pcase lispm-desktop--last-click
    (`(,last-key ,time (,x . ,y))
     (and (eq last-key key)
          (numberp double-click-time)
          (< (- (float-time) time) (/ double-click-time 1000.0))
          (<= (+ (abs (- (car press) x)) (abs (- (cdr press) y)))
              lispm-desktop-double-click-fuzz)))))

(defun lispm-desktop--press-select (event)
  "Select the desktop icon mouse EVENT is over, or none on the desktop
between them, and bring the desktop in front; return the icon's key."
  (select-window (posn-window (event-start event)))
  (setq lispm-desktop-finder--had-focus nil)
  (lispm-desktop-apps-set-frontmost 'desktop)
  (let ((key (lispm-desktop--item-at event)))
    (lispm-desktop--select key)
    key))

(defun lispm-desktop-mouse-select (event)
  "Select the desktop icon pressed by EVENT, as Mac OS 9 did on the press,
or none on the desktop between them, and drag the icon while the button
is held, see `lispm-desktop--drag'.  A click on the desktop brings the
desktop in front."
  (interactive "e")
  (let ((key (lispm-desktop--press-select event))
        (press (posn-x-y (event-start event))))
    (cond ((null key) (setq lispm-desktop--last-click nil))
          ((lispm-desktop--second-click-p key press)
           ;; The second click of a double click: open, never drag.
           (setq lispm-desktop--last-click nil)
           (lispm-desktop-open))
          ((lispm-desktop--drag key (posn-window (event-start event)) press)
           (setq lispm-desktop--last-click nil))
          (t (setq lispm-desktop--last-click (list key (float-time) press))))))

(defconst lispm-desktop-drag-threshold 6
  "Pixels the mouse moves, held down on an icon, before the icon is dragged:
far enough that a hand clicking, or double clicking, does not drag.")

(defun lispm-desktop--pointer (window)
  "Return the mouse's place in WINDOW's text area, in pixels: (X . Y), or
nil when it is over no frame of WINDOW's.  Over a child frame, such as
the dragged copy, it is carried into WINDOW's frame through the child's
position, so no screen coordinates are involved, which macOS reports
askew in full screen."
  (pcase-let ((`(,frame ,x . ,y) (mouse-pixel-position))
              (screen (window-frame window)))
    (when (and x y)
      (while (and frame (not (eq frame screen)) (frame-parent frame))
        (pcase-let ((`(,left . ,top) (frame-position frame)))
          (setq x (+ x left)
                y (+ y top)
                frame (frame-parent frame))))
      (when (eq frame screen)
        (pcase-let ((`(,left ,top . ,_) (window-inside-pixel-edges window)))
          (cons (- x left) (- y top)))))))

(defun lispm-desktop--cell-at (key window)
  "Return where the cell of icon KEY stands on the desktop in WINDOW."
  (let ((width (window-body-width window t))
        (height (1- (window-body-height window t))))
    (cdr (seq-find (lambda (entry) (eq (car (car entry)) key))
                   (lispm-desktop--layout width height)))))

(defun lispm-desktop--snap (x y width height taken)
  "Return the place on the grid nearest a cell dropped at X, Y of a desktop
WIDTH by HEIGHT, among those no cell at TAKEN, a list of (X Y), covers.
The grid is the column's: cells a column wide and a row apart, counted
from the edges nearest the drop, as the column counts from the right edge
and the Trash from the bottom, so a dropped icon lines up with them."
  (pcase-let* ((`(,cell-width . ,cell-height) (lispm-desktop--cell-size))
               (pitch (+ cell-height lispm-desktop-gap))
               (horizontal (if (> (+ x (/ cell-width 2)) (/ width 2)) :right :left))
               (vertical (if (> (+ y (/ cell-height 2)) (/ height 2)) :bottom :top))
               (columns (max 1 (/ (- width (* 2 lispm-desktop-margin)) cell-width)))
               (rows (lispm-desktop--rows height))
               (cells nil))
    (dotimes (column columns)
      (dotimes (row rows)
        (let* ((place (list horizontal (+ lispm-desktop-margin (* column cell-width))
                            vertical (+ lispm-desktop-margin (* row pitch))))
               (xy (lispm-desktop--place-xy place width height)))
          (push (list (+ (expt (- (car xy) x) 2) (expt (- (cdr xy) y) 2)) place xy) cells))))
    (setq cells (sort cells (lambda (a b) (< (car a) (car b)))))
    (nth 1 (or (seq-find (lambda (cell) (lispm-desktop--cell-free-p (nth 2 cell) taken)) cells)
               (car cells)))))

(defun lispm-desktop--drop (key x y window)
  "Leave icon KEY dropped with its cell's top left at X, Y of the desktop in
WINDOW, on the nearest free cell of the grid, see `lispm-desktop--snap'.
Every other icon is kept where it stands now, so that only KEY moves,
and the places are saved for the next start."
  (let* ((width (window-body-width window t))
         (height (1- (window-body-height window t)))
         (layout (lispm-desktop--layout width height))
         (others (seq-remove (lambda (entry) (eq (car (car entry)) key)) layout))
         (here (cdr (seq-find (lambda (entry) (eq (car (car entry)) key)) layout)))
         (place (lispm-desktop--snap x y width height (mapcar #'cdr others)))
         (places (mapcar (pcase-lambda (`((,item . ,_) ,item-x ,item-y))
                           (cons item
                                 (if (eq item key)
                                     place
                                   (lispm-desktop--xy-place item-x item-y width height))))
                         layout)))
    ;; Dropped back on its own cell, nothing moved: nothing is saved.
    (unless (equal (lispm-desktop--place-xy place width height)
                   (cons (car here) (cadr here)))
      (customize-save-variable 'lispm-desktop-icon-places places))))

(defun lispm-desktop--move-selected (columns rows)
  "Move the icon selected COLUMNS cells right and ROWS down, as dropping it
there would: onto the nearest free cell of the grid, see
`lispm-desktop--snap'.  An icon in the way is passed, as a drop beside it
would land back on the icon's own cell."
  (let* ((buffer (lispm-desktop-buffer))
         (key (or (buffer-local-value 'lispm-desktop--selected buffer)
                  (user-error (lispm-desktop-tr "No icon is selected"))))
         (window (or (get-buffer-window buffer) (user-error (lispm-desktop-tr "The desktop is not shown"))))
         (here (lispm-desktop--cell-at key window)))
    (pcase-let ((`(,cell-width . ,cell-height) (lispm-desktop--cell-size)))
      (let ((pitch (+ cell-height lispm-desktop-gap))
            (step 1))
        (while (and (<= step 8) (equal (lispm-desktop--cell-at key window) here))
          (lispm-desktop--drop key
                               (+ (car here) (* step columns cell-width))
                               (+ (cadr here) (* step rows pitch))
                               window)
          (setq step (1+ step)))))
    (with-current-buffer buffer
      (lispm-desktop--render))))

(defun lispm-desktop-move-icon-right ()
  "Move the icon selected a cell right."
  (interactive)
  (lispm-desktop--move-selected 1 0))

(defun lispm-desktop-move-icon-left ()
  "Move the icon selected a cell left."
  (interactive)
  (lispm-desktop--move-selected -1 0))

(defun lispm-desktop-move-icon-down ()
  "Move the icon selected a cell down."
  (interactive)
  (lispm-desktop--move-selected 0 1))

(defun lispm-desktop-move-icon-up ()
  "Move the icon selected a cell up."
  (interactive)
  (lispm-desktop--move-selected 0 -1))

(declare-function lispm-ui-popup-make-frame "lispm-ui-popup" (parent))
(declare-function lispm-ui-popup-dispose "lispm-ui-popup" (frame))
(declare-function lispm-ui-popup-fill "lispm-ui-popup" (frame text))
(declare-function lispm-ui-popup-set-size "lispm-ui-popup" (frame width height))

(defconst lispm-desktop-drag-opacity 0.5
  "How opaque the dragged copy of an icon is, as Mac OS 9's drag image was.")

(defun lispm-desktop--copy-frames (icon label window)
  "Return the dragged copy of ICON over LABEL, over the desktop in WINDOW,
hidden: (ICON . NAME), a borderless frame each, see
`lispm-desktop--copy-svgs', translucent as a whole, as no part of a child
frame can be clear.  Two frames hold no more than the icon and its name,
so the copy paints no piece of the desktop over the icons and windows it
passes."
  (let ((parent (window-frame window))
        (svgs (lispm-desktop--copy-svgs icon label)))
    (cl-flet ((make (svg)
                (let* ((frame (lispm-ui-popup-make-frame parent))
                       (image (create-image svg 'svg t :scale 1 :ascent 100
                                            :base-uri default-directory))
                       (size (image-size image t)))
                  (modify-frame-parameters frame `((child-frame-border-width . 0)
                                                   (background-color . ,(lispm-desktop--color))
                                                   (alpha . ,lispm-desktop-drag-opacity)))
                  (lispm-ui-popup-fill frame (propertize " " 'display image))
                  (lispm-ui-popup-set-size frame (car size) (cdr size))
                  frame)))
      (cons (make (car svgs)) (make (cdr svgs))))))

(defun lispm-desktop--copy-place (label x y)
  "Return where the dragged copy of an icon named LABEL stands with its
cell's top left at X, Y: ((ICON-X . ICON-Y) (NAME-X . NAME-Y)), in the
desktop's pixels.  The icon is centred at the top of the cell, its name
under it, as an icon itself is drawn, see `lispm-desktop--draw-icon'."
  (let* ((label-width (+ 8 (string-pixel-width (propertize label 'face 'lispm-ui-list))))
         (center (+ x (/ lispm-desktop-column 2))))
    (list (cons (- center (/ lispm-desktop-icon-size 2)) y)
          (cons (- center (/ label-width 2)) (+ y lispm-desktop-icon-size 4)))))

(defun lispm-desktop--frame-box (frame screen)
  "Return where FRAME, a child of SCREEN or of one of its children, stands
over SCREEN's inside: (LEFT TOP RIGHT BOTTOM) in pixels, or nil when it
does not stand over SCREEN."
  (pcase-let ((`(,left . ,top) (frame-position frame))
              (parent (frame-parent frame)))
    (while (and parent (not (eq parent screen)))
      (pcase-let ((`(,x . ,y) (frame-position parent)))
        (setq left (+ left x) top (+ top y) parent (frame-parent parent))))
    (when parent
      (list left top (+ left (frame-pixel-width frame)) (+ top (frame-pixel-height frame))))))

(defun lispm-desktop--window-at (x y screen)
  "Return the floating window in front at X, Y of SCREEN's inside, a
frame, or nil where the desktop shows."
  (seq-find (lambda (frame)
              (and (frame-parameter frame 'lispm-desktop-window)
                   (frame-visible-p frame)
                   (pcase (lispm-desktop--frame-box frame screen)
                     (`(,left ,top ,right ,bottom)
                      (and (<= left x right) (<= top y bottom))))))
            (frame-list-z-order screen)))

(defun lispm-desktop--color-under (x y screen)
  "Return the colour of what lies at X, Y of SCREEN's inside: the background
of the floating window in front there, or else the desktop's colour."
  (if-let* ((frame (lispm-desktop--window-at x y screen)))
      (frame-parameter frame 'background-color)
    (lispm-desktop--color)))

(defun lispm-desktop--place-copy (frames label x y window)
  "Put the copy's FRAMES, (ICON . NAME), of an icon named LABEL, with its
cell at X, Y of the desktop in WINDOW, and show them.  What shows
between the icon's lines, translucent as the rest, is the colour of what
the icon passes over: the desktop's, or a floating window's."
  (pcase-let* ((`(,left ,top . ,_) (window-inside-pixel-edges window))
               (`((,icon-x . ,icon-y) (,name-x . ,name-y)) (lispm-desktop--copy-place label x y))
               (half (/ lispm-desktop-icon-size 2))
               (under (lispm-desktop--color-under (+ left icon-x half) (+ top icon-y half)
                                                  (window-frame window))))
    (lispm-desktop-platinum-set-background (car frames) under)
    (set-frame-position (car frames) (+ left icon-x) (+ top icon-y))
    (set-frame-position (cdr frames) (+ left name-x) (+ top name-y))
    (dolist (frame (list (car frames) (cdr frames)))
      (unless (frame-visible-p frame)
        (make-frame-visible frame)))
    ;; Over the windows too, as Mac OS 9's drag image went.
    (lispm-desktop-platinum-keep-in-front (list (car frames) (cdr frames)) (window-frame window))))

(defun lispm-desktop--drag (key window press)
  "Drag icon KEY of the desktop in WINDOW while the mouse button is held,
from PRESS, where it was pressed in WINDOW's text area: (X . Y).
Return non-nil when the icon was dragged, nil for a click.
Once the mouse has moved a few pixels, a translucent copy of the icon and
its name follows it pixel by pixel, as Mac OS 9's drag image did, in
small frames of their own, the icon itself staying where it is, drawn
selected.  The move is measured from the press, not from where the mouse
was once the icon was drawn selected, so the copy keeps the pointer
where it grabbed the icon.  Let go, the icon lands on the grid, see
`lispm-desktop--drop'.  Escape or C-g gives up, and a press let go where
it was only selects.  An alias is taken off the desktop once let go on
the Trash, drawn selected while the pointer is on it, as Mac OS 9's
darkened under what was dragged there."
  (pcase-let* ((`(,cell-x ,cell-y) (lispm-desktop--cell-at key window))
               (spec (lispm-desktop--item key))
               (label (lispm-desktop--item-label spec))
               (frames nil)
               (to nil)
               (over nil)
               (result
                (unwind-protect
                    (lispm-desktop-platinum-track
                     (lambda (delta)
                       (when (or to (> (+ (expt (car delta) 2) (expt (cdr delta) 2))
                                       (expt lispm-desktop-drag-threshold 2)))
                         (setq to (cons (+ cell-x (car delta)) (+ cell-y (cdr delta))))
                         (unless frames
                           (setq frames (lispm-desktop--copy-frames (lispm-desktop--item-icon spec) label window)))
                         (lispm-desktop--place-copy frames label (car to) (cdr to) window)
                         (when (plist-get spec :alias)
                           (let ((trash (lispm-desktop--trash-at-p (+ (car press) (car delta))
                                                                   (+ (cdr press) (cdr delta)) window)))
                             (unless (eq trash over)
                               (setq over trash)
                               (lispm-desktop--select (if trash 'trash key)))))))
                     (lambda () (lispm-desktop--pointer window))
                     press)
                  (when frames
                    (lispm-ui-popup-dispose (car frames))
                    (lispm-ui-popup-dispose (cdr frames))))))
    (cond ((and to (car result) over) (lispm-desktop-remove-alias key))
          ((and to (car result))
           (lispm-desktop--drop key (car to) (cdr to) window)
           (lispm-desktop--render window))
          (over (lispm-desktop--select key)))
    ;; Dragged or not: a press let go where it was is a click.
    (and to t)))

(defun lispm-desktop--trash-at-p (x y window)
  "Return non-nil when the desktop's Trash shows at X, Y of the desktop in
WINDOW, its text area: no floating window is in front of it there."
  (and (eq (lispm-desktop--key-at x y) 'trash)
       (pcase-let ((`(,left ,top . ,_) (window-inside-pixel-edges window)))
         (not (lispm-desktop--window-at (+ left x) (+ top y) (window-frame window))))))

(defun lispm-desktop-drag-to-trash (icon label)
  "Drag a copy of ICON over LABEL, an item of a window over the desktop,
while the mouse button is held, as Finder dragged one out of its window.
Once the mouse has moved a few pixels, a translucent copy follows it, its
icon under the pointer, and the desktop's Trash is drawn selected while
the pointer is on it, as Mac OS 9's darkened under what was dragged
there.  Return non-nil when the item was let go on the Trash; nil when it
was let go elsewhere, given up with Escape or C-g, or not dragged: a
press let go where it was is a click.  Without the desktop in sight,
nothing is dragged."
  (when-let* ((buffer (lispm-desktop-buffer))
              (window (get-buffer-window buffer 'visible))
              (press (lispm-desktop--pointer window)))
    (let ((selected (buffer-local-value 'lispm-desktop--selected buffer))
          (frames nil)
          (moved nil)
          (over nil))
      (pcase-let ((`(,event . ,_)
                   (unwind-protect
                       (lispm-desktop-platinum-track
                        (lambda (delta)
                          (when (or moved (> (+ (expt (car delta) 2) (expt (cdr delta) 2))
                                             (expt lispm-desktop-drag-threshold 2)))
                            (setq moved t)
                            (let* ((x (+ (car press) (car delta)))
                                   (y (+ (cdr press) (cdr delta)))
                                   (trash (lispm-desktop--trash-at-p x y window)))
                              (unless frames
                                (setq frames (lispm-desktop--copy-frames icon label window)))
                              (lispm-desktop--place-copy frames label (- x (/ lispm-desktop-column 2))
                                                         (- y (/ lispm-desktop-icon-size 2)) window)
                              (unless (eq trash over)
                                (setq over trash)
                                (lispm-desktop--select (if trash 'trash selected))))))
                        (lambda () (lispm-desktop--pointer window))
                        press)
                     (when frames
                       (lispm-ui-popup-dispose (car frames))
                       (lispm-ui-popup-dispose (cdr frames)))
                     (when over
                       (lispm-desktop--select selected)))))
        (and event over t)))))

(defun lispm-desktop-arrange-icons ()
  "Arrange the desktop's icons as they stood at first: down the column at
the right edge, the Trash in the bottom corner.  However they were
dragged about, this puts them back."
  (interactive)
  (customize-save-variable 'lispm-desktop-icon-places nil)
  (lispm-desktop--render))

(declare-function lispm-ui-menu "lispm-ui-menu" (items &optional x y align))
(declare-function lispm-desktop-popup-frame-xy "lispm-desktop-popup" (position))
(declare-function lispm-desktop-characters-app-menu-items "lispm-desktop-characters" (app))

(defun lispm-desktop--arrange-items ()
  "Return the menu items arranging the desktop's icons."
  `((:label ,(lispm-desktop-tr "Arrange Icons") :action lispm-desktop-arrange-icons
            :enabled ,(and lispm-desktop-icon-places t))))

(defun lispm-desktop--menu (x y &optional align)
  "Pop up the desktop's menu at X, Y of the frame.
ALIGN is as `lispm-ui-menu' takes it.  The menu has Open for
the icon selected, and Remove from Desktop for an alias, then Arrange
Icons and the desktop picture, as Mac OS 9's desktop offered them."
  (let ((selected (buffer-local-value 'lispm-desktop--selected (lispm-desktop-buffer))))
    (lispm-ui-menu
     `(,@(when selected
           `((:label ,(lispm-desktop-tr "Open") :action lispm-desktop-open :key "M-o")
             ,@(when (fboundp 'lispm-desktop-characters-app-menu-items)
                 (lispm-desktop-characters-app-menu-items selected))
             ,@(when (plist-get (lispm-desktop--item selected) :alias)
                 `((:label ,(lispm-desktop-tr "Remove from Desktop") :action lispm-desktop-remove-from-desktop
                           :key "M-DEL")))
             separator))
       ,@(lispm-desktop--arrange-items)
       separator
       (:label ,(lispm-desktop-tr "Desktop Picture…") :action lispm-desktop-choose-picture)
       (:label ,(lispm-desktop-tr "No Desktop Picture") :action lispm-desktop-remove-picture
               :enabled ,(and lispm-desktop-picture t)))
     x y align)))

(cl-defgeneric lispm-desktop-background-context-menu (x y &optional align)
  "Pop up the background context menu at X, Y on the bare desktop,
configured by `:background-menu' in `lispm-ui-look-define'."
  (if-let* ((menu (lispm-desktop-look-property :background-menu)))
      (funcall menu x y)
    (lispm-desktop--menu x y align)))

(defun lispm-desktop-context-menu (event)
  "Pop up the desktop's menu where EVENT right-clicked, of the icon there.
The press selects the icon but never drags it: only the left button
drags, and the drag would wait for that button to rise."
  (interactive "e")
  (let ((hit (lispm-desktop--press-select event))
        (xy (lispm-desktop-popup-frame-xy event)))
    (if hit
        (lispm-desktop--menu (car xy) (cdr xy))
      (lispm-desktop-background-context-menu (car xy) (cdr xy)))))

(defun lispm-desktop--keyboard-menu ()
  "Pop up the desktop's menu from the keyboard, under the icon selected,
see `lispm-desktop-context-menu-function'.  An icon in the right half of the
desktop has the menu end at its right, so it stays on the desktop."
  (let* ((buffer (lispm-desktop-buffer))
         (window (get-buffer-window buffer))
         (body (window-body-pixel-edges window))
         (hit (assq (buffer-local-value 'lispm-desktop--selected buffer)
                    (buffer-local-value 'lispm-desktop--hits buffer))))
    (if (null hit)
        (lispm-desktop-background-context-menu (+ (car body) 40) (+ (cadr body) 40))
      (pcase-let ((`(,_ ,left ,_ ,right ,bottom) hit))
        (if (> left (/ (window-body-width window t) 2))
            (lispm-desktop--menu (+ (car body) right) (+ (cadr body) bottom) 'right)
          (lispm-desktop--menu (+ (car body) left) (+ (cadr body) bottom)))))))

(cl-defgeneric lispm-desktop-background-double-click (event)
  "Act on a double click on the desktop's bare background, configured by
`:background-double-click' in `lispm-ui-look-define'.
Mac OS 9 does nothing; PC looks open the Task List; Genera opens the
System Menu."
  (when-let* ((action (lispm-desktop-look-property :background-double-click)))
    (funcall action event)))

(defun lispm-desktop-mouse-open (event)
  "Open the desktop icon double-clicked by EVENT, or act on a double click
on the bare desktop, see `lispm-desktop-background-double-click'.
EVENT is the second click's release: the button is up, so nothing drags."
  (interactive "e")
  (if (lispm-desktop--press-select event)
      (progn
        (setq lispm-desktop--last-click nil)
        (lispm-desktop-open))
    (lispm-desktop-background-double-click event)))

(defun lispm-desktop-deselect ()
  "Select no desktop icon: a click on the desktop itself, which brings the
desktop in front."
  (interactive)
  (setq lispm-desktop-finder--had-focus nil)
  (lispm-desktop-apps-set-frontmost 'desktop)
  (lispm-desktop--select nil)
  (when (and (null (lispm-desktop-icon-side))
             (fboundp 'lispm-desktop-genera-listener-abort))
    (call-interactively #'lispm-desktop-genera-listener-abort)))

(cl-defgeneric lispm-desktop-background-open ()
  "Act on pressing Open (Return) on the bare desktop with no icon selected,
configured by `:background-open' in `lispm-ui-look-define'."
  (when-let* ((action (lispm-desktop-look-property :background-open)))
    (if (commandp action)
        (call-interactively action)
      (funcall action))))

(defun lispm-desktop-open ()
  "Open the selected desktop icon, or act on the bare desktop via
`lispm-desktop-background-open'."
  (interactive)
  (if-let* ((key (buffer-local-value 'lispm-desktop--selected (lispm-desktop-buffer)))
            (command (plist-get (lispm-desktop--item key) :command)))
      (progn
        (lispm-desktop--select nil)
        (call-interactively command))
    (lispm-desktop-background-open)))

(defun lispm-desktop--step (direction)
  "Select the icon DIRECTION (1 or -1) from the selected one, wrapping around."
  (if (lispm-desktop-icon-side)
      (let* ((keys (mapcar #'car (lispm-desktop--items)))
             (index (seq-position keys lispm-desktop--selected)))
        (when keys
          (lispm-desktop--select (nth (lispm-ui-modal-cycle index direction (length keys)) keys))))
    (if (> direction 0)
        (when (fboundp 'lispm-desktop-genera-listener-history-next)
          (call-interactively #'lispm-desktop-genera-listener-history-next))
      (when (fboundp 'lispm-desktop-genera-listener-history-previous)
        (call-interactively #'lispm-desktop-genera-listener-history-previous)))))

(defun lispm-desktop-select-next ()
  "Select the next desktop icon down."
  (interactive)
  (lispm-desktop--step 1))

(defun lispm-desktop-select-previous ()
  "Select the next desktop icon up."
  (interactive)
  (lispm-desktop--step -1))

;;;; Aliases

(defun lispm-desktop-alias-possible-p (app)
  "Return non-nil when an alias of APP, a key of `lispm-desktop-apps', can
be made on the desktop: APP is one an alias can stand for, see
`lispm-desktop--alias-app-p', and neither an alias of it nor an icon of
the desktop's own standing for it, as Emacs's, is there yet."
  (and (lispm-desktop--alias-app-p app)
       (not (memq app lispm-desktop-aliases))
       (not (assq app lispm-desktop-items))))

(defun lispm-desktop--read-app (prompt)
  "Read with PROMPT the name of an application an alias can be made of;
return its key."
  (let ((names (seq-keep (pcase-lambda (`(,app . ,_))
                           (when (lispm-desktop-alias-possible-p app)
                             (cons (lispm-desktop-apps-name app) app)))
                         lispm-desktop-apps)))
    (unless names
      (user-error (lispm-desktop-tr "Every application is on the desktop already")))
    (cdr (assoc (completing-read prompt names nil t) names))))

(defun lispm-desktop-make-alias (app)
  "Make an alias of the application APP on the desktop, as Mac OS 9's Make
Alias did, and select it.  It opens APP as APP's own icon would, and
stands in the column's first free cell; it is there at every later
start, see `lispm-desktop-aliases'."
  (interactive (list (lispm-desktop--read-app (lispm-desktop-tr "Make an alias of: "))))
  (let ((name (or (lispm-desktop-apps-name app) (symbol-name app))))
    (unless (lispm-desktop-alias-possible-p app)
      (user-error (if (lispm-desktop--alias-app-p app)
                      (lispm-desktop-tr "“%s” is already on the desktop")
                    (lispm-desktop-tr "“%s” cannot have an alias on the desktop"))
                  name))
    (customize-save-variable 'lispm-desktop-aliases (append lispm-desktop-aliases (list app)))
    (lispm-desktop--select app)
    (message (lispm-desktop-tr "An alias of “%s” is on the desktop") name)))

(defun lispm-desktop-remove-alias (app)
  "Take the alias of the application APP off the desktop, and forget where
it stood; APP itself stays."
  (when (memq app lispm-desktop-aliases)
    (customize-save-variable 'lispm-desktop-aliases (remq app lispm-desktop-aliases))
    (when (assq app lispm-desktop-icon-places)
      (customize-save-variable 'lispm-desktop-icon-places
                               (assq-delete-all app (copy-alist lispm-desktop-icon-places))))
    (when-let* ((buffer (get-buffer lispm-desktop-buffer-name)))
      (with-current-buffer buffer
        (when (eq lispm-desktop--selected app)
          (setq lispm-desktop--selected nil)))
      (lispm-desktop--render))))

(defun lispm-desktop-remove-from-desktop ()
  "Take the alias selected off the desktop, as Command-Delete threw an
alias away in Mac OS 9; its application stays.  The desktop's own icons
stay where they are."
  (interactive)
  (let* ((key (or (buffer-local-value 'lispm-desktop--selected (lispm-desktop-buffer))
                  (user-error (lispm-desktop-tr "No icon is selected"))))
         (spec (lispm-desktop--item key)))
    (unless (plist-get spec :alias)
      (user-error (lispm-desktop-tr "“%s” cannot be taken off the desktop") (lispm-desktop--item-label spec)))
    (lispm-desktop-remove-alias key)))

;;;; Painting

(defvar-local lispm-desktop--background nil
  "Face remapping cookies colouring a desktop buffer.")

(defvar-local lispm-desktop--drawn-coach-mark nil
  "The coach mark drawn on the desktop the last time it was rendered.")

(defun lispm-desktop--paint-buffer (buffer)
  "Colour BUFFER as the desktop, its fringes included."
  (with-current-buffer buffer
    (mapc #'face-remap-remove-relative lispm-desktop--background)
    (setq lispm-desktop--background
          (list (face-remap-add-relative 'default :background (lispm-desktop--color))
                (face-remap-add-relative 'fringe :background (lispm-desktop--color))))))

(defun lispm-desktop--paint ()
  "Colour the desktop, its background and its names from the palette."
  (when lispm-ui-current-palette
    (let ((content (lispm-ui-color :content))
          (text (lispm-ui-color :text)))
      (set-face-attribute 'lispm-desktop-label nil
                          :inherit 'lispm-ui-list :background content :foreground text)
      (set-face-attribute 'lispm-desktop-label-selected nil
                          :inherit 'lispm-ui-list :background text :foreground content)
      (dolist (name (list lispm-desktop-buffer-name lispm-desktop-empty-buffer-name))
        (when-let* ((buffer (get-buffer name)))
          (lispm-desktop--paint-buffer buffer)))
      (when-let* ((buffer (get-buffer lispm-desktop-buffer-name)))
        (with-current-buffer buffer
          (setq-local mode-line-format (lispm-desktop-mode-line-format))
          (force-mode-line-update t))
        (lispm-desktop--render)))))

(defvar evil-emacs-state-cursor)
(defvar evil-normal-state-cursor)

(cl-defgeneric lispm-desktop-mode-line-format ()
  "Return the `mode-line-format' of the root desktop buffer, or nil,
configured by `:mode-line' in `lispm-ui-look-define'."
  (lispm-desktop-look-property :mode-line))

(defun lispm-desktop--bare ()
  "Strip the current buffer's windows to the desktop: no title bar, no
bottom edge, no cursor, fringes or line numbers, and its one line never
wrapped, which would hold a column for the wrapping mark.  Visual line
mode is turned off first: turned off, it restores the lines it found."
  (visual-line-mode -1)
  (setq-local mode-line-format (lispm-desktop-mode-line-format)
              header-line-format nil
              tab-line-format nil
              cursor-type nil
              truncate-lines t
              auto-hscroll-mode nil
              scroll-margin 0
              scroll-conservatively 101
              auto-window-vscroll nil
              line-spacing 0
              ;; Fringes on both sides, however thin, keep Emacs from holding
              ;; the last column of the text area for its truncation mark,
              ;; which a picture as wide as the window would stop short of.
              left-fringe-width 1
              right-fringe-width 1
              show-trailing-whitespace nil
              evil-emacs-state-cursor '(nil)
              evil-normal-state-cursor '(nil))
  (when (fboundp 'display-line-numbers-mode)
    (display-line-numbers-mode -1)))

(define-derived-mode lispm-desktop-mode special-mode "Desktop"
  "Major mode of the desktop, the place behind every window.
\\{lispm-desktop-mode-map}"
  (lispm-desktop--bare)
  (setq-local revert-buffer-function (lambda (&rest _) (lispm-desktop--render))
              lispm-desktop-paste-function #'lispm-desktop-yank
              lispm-desktop-context-menu-function #'lispm-desktop--keyboard-menu)
  (add-hook 'window-size-change-functions #'lispm-desktop--on-window-change nil t)
  (add-hook 'window-buffer-change-functions #'lispm-desktop--on-window-change nil t)
  (add-hook 'lispm-desktop-tty-images-ready-hook #'lispm-desktop--render))

(defvar-keymap lispm-desktop-empty-mode-map
  :doc "Keymap of the desktop's background: nothing to click."
  "<down-mouse-1>" #'ignore
  "<mouse-1>" #'ignore
  "q" #'ignore)

(define-derived-mode lispm-desktop-empty-mode special-mode "Desktop"
  "Major mode of the desktop's colour without its icons, the background of
a workspace whose main area holds nothing else."
  (lispm-desktop--bare))

(defun lispm-desktop-buffer ()
  "Return the desktop's buffer, made when missing."
  (or (get-buffer lispm-desktop-buffer-name)
      (with-current-buffer (get-buffer-create lispm-desktop-buffer-name)
        (lispm-desktop-mode)
        (setq lispm-desktop--background nil)
        (lispm-desktop--paint)
        (current-buffer))))

(defun lispm-desktop-empty-buffer ()
  "Return the desktop's background buffer, made when missing."
  (or (get-buffer lispm-desktop-empty-buffer-name)
      (with-current-buffer (get-buffer-create lispm-desktop-empty-buffer-name)
        (lispm-desktop-empty-mode)
        (when lispm-ui-current-palette
          (lispm-desktop--paint-buffer (current-buffer)))
        (current-buffer))))

;;;; The desktop's workspace

(defun lispm-desktop-show-in-new-tab (buffer)
  "Show BUFFER in the window of a workspace being made, in place; return nil.
This is how a `tab-bar-new-tab-choice' shows a new workspace's first
buffer.  A buffer returned to tab-bar instead is shown by
`switch-to-buffer', which obeys `display-buffer-alist' while the old
workspace's window is still the one selected: from a session's window,
an agent's or a terminal's, the buffer would be put beside the session,
and the session carried into the new workspace; from the desktop, a
document would be sent to the editor."
  (let ((window (selected-window)))
    (set-window-dedicated-p window nil)
    (set-window-buffer window buffer)
    (set-window-start window 1))
  nil)

(defun lispm-desktop--new-tab-empty ()
  "Show the desktop's colour in a workspace being made; return nil.
A `tab-bar-new-tab-choice', see `lispm-desktop-show-in-new-tab'."
  (lispm-desktop-show-in-new-tab (lispm-desktop-empty-buffer)))

(defun lispm-desktop--new-tab-desktop ()
  "Show the desktop in its workspace being made; return nil.
A `tab-bar-new-tab-choice', see `lispm-desktop-show-in-new-tab'."
  (lispm-desktop-show-in-new-tab (lispm-desktop-buffer)))

(defun lispm-desktop--tab-p (&optional frame)
  "Return non-nil when FRAME, by default the selected one, is in the
desktop's workspace."
  (equal (alist-get 'name (tab-bar--current-tab nil frame)) lispm-desktop-tab-name))

(defvar lispm-desktop-empty-function nil
  "Function filling WINDOW, its one argument, of a workspace whose main area
holds nothing; it returns nil to leave WINDOW to the desktop's colour.
The editor shows Emacs's own startup screen there.")

(defun lispm-desktop-show (&optional window)
  "Show the desktop in WINDOW, by default the selected window.
In the desktop's workspace it shows with its icons; in any other, where
the main area holds nothing else, what `lispm-desktop-empty-function' shows,
or the desktop's bare colour."
  (let ((window (or window (selected-window))))
    (set-window-dedicated-p window nil)
    (cond ((lispm-desktop--tab-p (window-frame window))
           (set-window-buffer window (lispm-desktop-buffer))
           (lispm-desktop--render window))
          ((and lispm-desktop-empty-function (funcall lispm-desktop-empty-function window)))
          (t (set-window-buffer window (lispm-desktop-empty-buffer))))))

(defun lispm-desktop-p (&optional window)
  "Return non-nil when WINDOW, by default the selected one, shows the desktop."
  (member (buffer-name (window-buffer window))
          (list lispm-desktop-buffer-name lispm-desktop-empty-buffer-name)))

(defun lispm-desktop--select-tab (&optional frame)
  "Select the desktop's workspace in FRAME, made when missing: the desktop
alone, filling the frame."
  (with-selected-frame (or frame (selected-frame))
    (let ((already (lispm-desktop--tab-p)))
      (if-let* ((index (tab-bar--tab-index-by-name lispm-desktop-tab-name)))
          (unless already
            (tab-bar-select-tab (1+ index)))
        (let ((tab-bar-new-tab-choice #'lispm-desktop--new-tab-desktop))
          (tab-bar-new-tab))
        (tab-bar-rename-tab lispm-desktop-tab-name))
      (let ((window (car (lispm-desktop-main-area--windows))))
        (when (or (not already)
                  (cdr (window-list nil 'no-mini))
                  (not (eq (window-buffer window) (get-buffer lispm-desktop-buffer-name)))
                  (zerop (buffer-size (window-buffer window))))
          (when (or (cdr (window-list nil 'no-mini)) (not (lispm-desktop-p window)))
            (let ((ignore-window-parameters t))
              (delete-other-windows window)))
          (lispm-desktop-show window))))))

(defvar lispm-desktop-activate-hook nil
  "Hook run when the desktop comes in front, as windows left over it show.")

(defun lispm-desktop-activate ()
  "Bring the desktop in front: its workspace, the floating editor left over it."
  (interactive)
  (let ((screen (lispm-desktop-apps-screen)))
    (unless (eq (selected-frame) screen)
      (if (or (not (framep screen)) (frame-visible-p screen))
          (select-frame-set-input-focus screen)
        (select-frame screen 'norecord)))
    (lispm-desktop--select-tab screen))
  (lispm-desktop-apps-set-frontmost 'desktop)
  (run-hooks 'lispm-desktop-activate-hook))

(defun lispm-desktop--on-new-workspace (&rest _)
  "Show the desktop's colour in a new workspace that opened onto *scratch*."
  (let ((window (selected-window)))
    (when (and (equal (buffer-name (window-buffer window)) "*scratch*")
               (not (window-parameter window 'window-side)))
      (lispm-desktop-show window))))

;;;; The desktop's menus

(defun lispm-desktop--file-items ()
  "Return the items of the desktop's File menu.  Open, Close Window, Make
Alias on Desktop and Move to Trash act on the Finder window when it had
the keyboard last, else on the desktop, where an alias selected is
removed in place of being moved to the Trash."
  (let* ((finder (and (fboundp 'lispm-desktop-finder-shown-p) (lispm-desktop-finder-shown-p)))
         (in-finder (and finder (bound-and-true-p lispm-desktop-finder--had-focus)))
         (selected (buffer-local-value 'lispm-desktop--selected (lispm-desktop-buffer)))
         (alias (and selected (not in-finder) (plist-get (lispm-desktop--item selected) :alias))))
    `((:label ,(lispm-desktop-tr "New Folder…") :action lispm-desktop-finder-new-folder
              :enabled ,(and finder (lispm-desktop-finder-real-p) t))
      (:label ,(lispm-desktop-tr "Open") :action ,(if in-finder 'lispm-desktop-finder-open 'lispm-desktop-open)
              :enabled ,(and (or in-finder selected) t))
      (:label ,(lispm-desktop-tr "Close Window") :action lispm-desktop-finder-close :enabled ,(and finder t))
      separator
      (:label ,(lispm-desktop-tr "Make Alias on Desktop") :action lispm-desktop-finder-make-alias :key "M-m"
              :enabled ,(and in-finder (lispm-desktop-finder-alias-p)))
      ,(if alias
           `(:label ,(lispm-desktop-tr "Remove from Desktop") :action lispm-desktop-remove-from-desktop
                    :key "M-DEL")
         `(:label ,(if in-finder (lispm-desktop-finder-trash-label) (lispm-desktop-tr "Move to Trash"))
                  :action lispm-desktop-finder-move-to-trash :key "M-DEL"
                  :enabled ,(and in-finder (lispm-desktop-finder-trash-p))))
      separator
      ,@(mapcar (lambda (item)
                  (list :label (lispm-desktop--item-label (cdr item))
                        :action (plist-get (cdr item) :command)))
                (lispm-desktop--items)))))

(defun lispm-desktop--special-items ()
  "Return the items of the desktop's Special menu, Mac OS 9's last ones,
and last, where its Logout was, LispM started in Focus Mode, its
terminal, from then on, where LispM Agent has it; Focus Mode now is in
the Application menu."
  `(,@(when (fboundp 'restart-emacs)
        `((:label ,(lispm-desktop-tr "Restart") :action restart-emacs)))
    (:label ,(lispm-desktop-tr "Shut Down") :action save-buffers-kill-emacs)
    ,@(when (lispm-desktop-lispm-terminal-available-p)
        `(separator
          (:label ,(lispm-desktop-tr "Start in Focus Mode…") :action lispm-desktop-start-as-terminal)))))

(defun lispm-desktop--view-items ()
  "Return the items of the desktop's View menu."
  (lispm-desktop--arrange-items))

(defvar lispm-desktop-help-items-function nil
  "Function returning the items of the desktop's Help menu, as
`lispm-ui-menu' takes them, or nil for no Help menu.")

(defun lispm-desktop--help-items ()
  "Return the items of the desktop's Help menu."
  (funcall lispm-desktop-help-items-function))

(defun lispm-desktop-menus ()
  "Return the desktop's menus, for the menu bar while it is in front: as
the Finder's, File, View, Go and Special, and Help last, when there is
help to give, see `lispm-desktop-help-items-function'."
  `((lispm-desktop-menu-file ,(lispm-desktop-tr "File") lispm-desktop--file-items)
    (lispm-desktop-menu-view ,(lispm-desktop-tr "View") lispm-desktop--view-items)
    (lispm-desktop-menu-go ,(lispm-desktop-tr "Go") lispm-desktop-finder--go-items)
    (lispm-desktop-menu-special ,(lispm-desktop-tr "Special") lispm-desktop--special-items)
    ,@(when lispm-desktop-help-items-function
        `((lispm-desktop-menu-help ,(lispm-desktop-tr "Help") lispm-desktop--help-items)))))

(defun lispm-desktop--scroll-bar (buffer)
  "Say no scroll bar for BUFFER, the desktop or its empty window.
This is one of `lispm-desktop-platinum-scroll-bar-functions'."
  (let ((mode (buffer-local-value 'major-mode buffer)))
    (and (or (provided-mode-derived-p mode 'lispm-desktop-mode)
             (provided-mode-derived-p mode 'lispm-desktop-empty-mode))
         'no)))

(defun lispm-desktop--coach-mark-changed (mark)
  "Redraw the desktop only when the coach mark changed or was present."
  (let ((buf (get-buffer lispm-desktop-buffer-name)))
    (when (or mark (and buf (buffer-local-value 'lispm-desktop--drawn-coach-mark buf)))
      (lispm-desktop--render))))

(defun lispm-desktop-setup-desktop ()
  "Put the desktop behind every window, and start Emacs on it.
Its settings take effect when changed however they are, a `setq' in
personal.el included, its icons' names follow a change of language, and
the Trash is looked at every few seconds."
  (setq initial-buffer-choice #'lispm-desktop-empty-buffer
        tab-bar-new-tab-choice #'lispm-desktop--new-tab-empty)
  (dolist (setting '(lispm-desktop-color lispm-desktop-picture lispm-desktop-picture-position
                     lispm-desktop-icon-places lispm-desktop-aliases))
    (add-variable-watcher setting #'lispm-desktop--setting-changed))
  (lispm-desktop-check-trash)
  (unless lispm-desktop--trash-timer
    (setq lispm-desktop--trash-timer (run-with-timer 5 5 #'lispm-desktop--trash-tick)))
  (add-hook 'tab-bar-tab-post-open-functions #'lispm-desktop--on-new-workspace)
  ;; Windows' outlines are drawn over the desktop's colour, and closing
  ;; the main area's last window uncovers the desktop.
  (setq lispm-desktop-platinum-desktop-color-function #'lispm-desktop--color
        lispm-desktop-platinum-last-window-function #'lispm-desktop-show)
  (add-hook 'lispm-desktop-platinum-scroll-bar-functions #'lispm-desktop--scroll-bar)
  (add-hook 'enable-theme-functions (lambda (&rest _) (lispm-desktop--paint)) 90)
  ;; The icons' names are drawn in the language LispM speaks, and their
  ;; layout follows the look.
  (add-hook 'lispm-desktop-language-changed-hook #'lispm-desktop--paint)
  (add-hook 'lispm-desktop-look-changed-hook #'lispm-desktop--paint)
  (add-hook 'lispm-desktop-platinum-coach-mark-functions #'lispm-desktop--coach-mark-changed)
  (add-hook 'window-setup-hook #'lispm-desktop-activate 95))

(provide 'lispm-desktop-surface)
;;; lispm-desktop-surface.el ends here
