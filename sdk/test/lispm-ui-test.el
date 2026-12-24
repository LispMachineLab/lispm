;;; lispm-ui-test.el --- Tests of LispM UI  -*- lexical-binding: t; -*-

;; Copyright (C) 2026  Ryan.K

;; Author: Ryan.K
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

;; The tests of every part of LispM UI, run with `make test'; `make i18n'
;; runs `lispm-ui-test-report-catalogs'.

;;; Code:

(require 'ert)
(require 'hl-line)
(require 'cl-lib)
(require 'seq)
(require 'subr-x)
(require 'wid-edit)
(require 'lispm-ui)
(require 'lispm-kit-i18n-check)

;; Stubbing a subr with `cl-letf' makes Emacs install a trampoline for that
;; subr to be called from compiled code, which takes seconds the first time
;; in a process for each subr.  The tests stub subrs, and what they stub is
;; called from Emacs Lisp, which reads the stubs.
(setq native-comp-enable-subr-trampolines nil)
(when (boundp 'comp-enable-subr-trampolines)
  (setq comp-enable-subr-trampolines nil))

(defconst lispm-ui-test--directory
  (file-name-directory (directory-file-name (file-name-directory (or load-file-name buffer-file-name))))
  "The directory of LispM UI's sources.")

(defun lispm-ui-test--wait (predicate &optional seconds)
  "Run the event loop until PREDICATE holds or SECONDS (default 5) pass."
  (let ((deadline (+ (float-time) (or seconds 5))))
    (while (and (not (funcall predicate)) (< (float-time) deadline))
      (accept-process-output nil 0.02))
    (funcall predicate)))

;;;; Standing alone

(defun lispm-ui-test--source-files ()
  "Return LispM UI's Lisp files."
  (directory-files lispm-ui-test--directory t "\\`lispm-.*\\.el\\'"))

(ert-deftest lispm-ui-test-knows-no-desktop ()
  "LispM UI knows of no desktop: no file of it but its tests names the
desktop's code or its look, as the App Store's tests check of every
package; a desktop dresses LispM UI, never the reverse."
  (dolist (file (directory-files-recursively lispm-ui-test--directory "" nil
                                             (lambda (dir)
                                               ;; .deps holds what CI checks out beside it.
                                               (not (member (file-name-nondirectory dir) '(".git" ".deps" "test"))))))
    (unless (member (file-name-nondirectory file) '("LICENSE"))
      (with-temp-buffer
        (insert-file-contents file)
        (let ((case-fold-search t))
          (should-not (and (re-search-forward (concat "lispm-" "desktop\\|" "plat" "inum") nil t)
                           (format "%s:%d" (file-relative-name file lispm-ui-test--directory)
                                   (line-number-at-pos)))))))))

(ert-deftest lispm-ui-test-requires-only-itself ()
  "LispM UI requires no LispM package but itself: each part requires
Emacs's own libraries and parts of this repository (`lispm-ui',
`lispm-kit', `lispm-finder', `lispm-prebuilt'), and the main file
every `lispm-ui-*' part."
  (dolist (file (lispm-ui-test--source-files))
    (with-temp-buffer
      (insert-file-contents file)
      (emacs-lisp-mode)
      (while (re-search-forward "(require '\\([^ )]+\\)" nil t)
        (let ((feature (match-string 1)))
          (unless (nth 8 (syntax-ppss))
            (should-not (and (string-prefix-p "lispm-" feature)
                             (not (string-prefix-p "lispm-ui" feature))
                             (not (string-prefix-p "lispm-kit" feature))
                             (not (string-prefix-p "lispm-sdk" feature))
                             (not (string-prefix-p "lispm-exec" feature))
                             (not (string-prefix-p "lispm-local-http" feature))
                             (not (string-prefix-p "lispm-websocket" feature))
                             (not (string-prefix-p "lispm-llm-provider" feature))
                             (not (string-prefix-p "lispm-finder" feature))
                             (not (string-prefix-p "lispm-prebuilt" feature))
                             (format "%s requires %s" (file-name-nondirectory file) feature))))))))
  (let ((main (with-temp-buffer
                (insert-file-contents (expand-file-name "lispm-ui.el" lispm-ui-test--directory))
                (buffer-string))))
    (dolist (file (directory-files lispm-ui-test--directory t "\\`lispm-ui-.*\\.el\\'"))
      (let ((feature (file-name-base file)))
        (should (string-search (format "(require '%s)" feature) main))))))

(ert-deftest lispm-ui-test-installed-without-tests ()
  "Installed as a package, LispM UI's tests are not byte-compiled with it:
they load what only a checkout has, as the goldens, and compiling them
would report an error where nothing is wrong."
  (require 'package)
  (let ((ignored (package--parse-elpaignore
                  (package-desc-create :name 'lispm-ui :dir lispm-ui-test--directory))))
    (should (seq-some (lambda (regexp)
                        (string-match-p regexp (expand-file-name "test" lispm-ui-test--directory)))
                      ignored))
    (should-not (seq-some (lambda (regexp)
                            (string-match-p regexp (expand-file-name "lispm-ui.el" lispm-ui-test--directory)))
                          ignored))))

;;;; lispm-ui-base

(ert-deftest lispm-ui-test-base ()
  "A batch Emacs is no text terminal, and lengths stay pixels there; a
text terminal counts a cell for eight pixels."
  (should (file-directory-p (expand-file-name "i18n" lispm-ui-directory)))
  (should-not (lispm-ui-tty-p))
  (should (= (lispm-ui-px 12) 12))
  (cl-letf (((symbol-function 'lispm-ui-tty-p) (lambda (&rest _) t)))
    (should (= (lispm-ui-px 12) 2))
    (should (= (lispm-ui-px 3) 0))))

;;;; What the desktop drew

(defmacro lispm-ui-test--with-faces-uncoloured (&rest body)
  "Run BODY with LispM UI's text faces in no colour of their own, as
before a palette colours them: what is drawn then takes its colours from
the palette alone, whatever tests before coloured the faces in."
  (declare (indent 0))
  `(let ((saved (mapcar (lambda (face) (cons face (face-attribute face :foreground)))
                        (seq-filter #'facep '(lispm-ui-title lispm-ui-list lispm-ui-small
                                                             lispm-ui-menu-item lispm-ui-menu-item-highlight
                                                             lispm-ui-menu-item-disabled)))))
     (unwind-protect
         (progn
           (dolist (entry saved) (set-face-attribute (car entry) nil :foreground 'unspecified))
           ,@body)
       (dolist (entry saved) (set-face-attribute (car entry) nil :foreground (cdr entry))))))

(require 'lispm-ui-golden (expand-file-name "test/lispm-ui-golden.el" lispm-ui-test--directory))

(ert-deftest lispm-ui-test-draws-as-the-desktop-drew ()
  "LispM UI's palettes, drawings, lines and forms are those LispM Desktop
made before they moved here, see test/lispm-ui-golden.el.  What needs
XML parsed is left out where Emacs cannot parse it, and forms drawn with
Emacs's widgets where Emacs is of another version than wrote them."
  (let* ((golden (lispm-ui-golden-read))
         (emacs (alist-get :emacs golden)))
    (setq golden (assq-delete-all :emacs golden))
    (should (equal (mapcar #'car golden) (mapcar #'car lispm-ui-golden-cases)))
    (lispm-ui-test--with-faces-uncoloured
      (pcase-dolist (`(,name ,form) lispm-ui-golden-cases)
        (unless (or (and (memq name lispm-ui-golden-xml-cases)
                         (not (fboundp 'libxml-parse-xml-region)))
                    (and (memq name lispm-ui-golden-widget-cases)
                         (not (eql emacs emacs-major-version))))
          (should (equal (list name (lispm-ui-golden-eval form))
                         (list name (alist-get name golden)))))))))

;;;; lispm-ui-palette

(defmacro lispm-ui-test--with-theme (colors &rest body)
  "Run BODY with the theme's faces giving COLORS, (CONTENT TEXT DIM
ACCENT), LispM UI's palette, its faces and its hooks as they are kept
apart from the rest of Emacs."
  (declare (indent 1))
  `(pcase-let ((`(,content ,text ,dim ,accent) ,colors))
     (let ((lispm-ui-current-palette nil)
           (lispm-ui-palette-generation 0)
           (lispm-ui-palette-functions nil)
           (lispm-ui-palette-changed-hook nil)
           (faces (mapcar (lambda (face) (cons face (copy-sequence (face-all-attributes face))))
                          '(lispm-ui-title lispm-ui-title-inactive lispm-ui-small lispm-ui-field lispm-ui-field-focused
                            lispm-ui-button lispm-ui-button-pressed))))
       (cl-letf (((symbol-function 'face-background)
                  (lambda (face &rest _) (and (eq face 'default) content)))
                 ((symbol-function 'face-foreground)
                  (lambda (face &rest _)
                    (pcase face ('default text) ('shadow dim) ('font-lock-constant-face accent)))))
         (unwind-protect (progn ,@body)
           (pcase-dolist (`(,face . ,attributes) faces)
             (apply #'set-face-attribute face nil
                    (apply #'append (mapcar (pcase-lambda (`(,key . ,value)) (list key value))
                                            attributes)))))))))

(ert-deftest lispm-ui-test-palette-update ()
  "The palette is derived from the theme's faces, the colours a function
of `lispm-ui-palette-functions' names put in place, a later function's
winning; each is a generation later, LispM UI's faces take its colours,
and `lispm-ui-palette-changed-hook' runs.  A theme whose colours cannot
be read leaves the palette as it was."
  (lispm-ui-test--with-theme '("#DDDDDD" "#000000" "#777777" "#6363CE")
    (let ((changed 0))
      (add-hook 'lispm-ui-palette-changed-hook (lambda () (setq changed (1+ changed))))
      (should (equal (lispm-ui-palette-update)
                     (lispm-ui-derive-palette "#DDDDDD" "#000000" "#777777" "#6363CE")))
      (should (= lispm-ui-palette-generation 1))
      (should (= changed 1))
      (should (equal (face-attribute 'lispm-ui-field :background) "#DDDDDD"))
      ;; Drawn over a theme's `widget-field', a field takes none of its lines.
      (dolist (line '(:underline :overline :strike-through))
        (should (null (face-attribute 'lispm-ui-field line)))
        (should (null (face-attribute 'lispm-ui-form-area line))))
      (should (equal (plist-get (face-attribute 'lispm-ui-field-focused :box) :color) "#6363CE"))
      (should (equal (face-attribute 'lispm-ui-button :background) (lispm-ui-color :chrome)))
      (should (eq (face-attribute 'lispm-ui-small :inherit) 'lispm-ui-list))
      (should (equal (face-attribute 'lispm-ui-title-inactive :foreground) (lispm-ui-color :muted)))
      (should (eq (face-attribute 'lispm-ui-title-inactive :inherit) 'unspecified))
      (setq lispm-ui-palette-functions (list (lambda () '(:chrome "#CCCCCC" :focus "#FF0000"))
                                             (lambda () '(:focus "#00FF00"))))
      (lispm-ui-palette-update)
      (should (equal (lispm-ui-color :chrome) "#CCCCCC"))
      (should (equal (lispm-ui-color :focus) "#00FF00"))
      (should (equal (lispm-ui-color :outline) "#212121"))
      (should (= lispm-ui-palette-generation 2))
      (let ((palette lispm-ui-current-palette))
        (cl-letf (((symbol-function 'face-background) #'ignore))
          (should-not (lispm-ui-palette-update)))
        (should (eq lispm-ui-current-palette palette))
        (should (= lispm-ui-palette-generation 2))
        (should (= changed 2))))))

(ert-deftest lispm-ui-test-palette-follows-theme ()
  "Following the theme derives the palette at once, and again as a theme
is enabled."
  (lispm-ui-test--with-theme '("#282a36" "#f8f8f2" "#6272a4" "#bd93f9")
    (let ((enable-theme-functions nil))
      (lispm-ui-palette-follow-theme)
      (should (memq #'lispm-ui-palette-update enable-theme-functions))
      (should (equal (lispm-ui-color :content) "#282a36"))
      (run-hook-with-args 'enable-theme-functions 'some-theme)
      (should (= lispm-ui-palette-generation 2)))))

(ert-deftest lispm-ui-test-greys ()
  "In the classic palette every grey is itself; in another, the greys
above the chrome lean toward its light, those below toward its outline."
  (let ((classic '(:chrome "#dddddd" :light "#ffffff" :outline "#000000")))
    (dolist (level '(#x00 #x44 #x88 #xCC #xDD #xEE #xFF))
      (should (equal (lispm-ui-grey classic level) (format "#%02x%02x%02x" level level level)))))
  (let ((other '(:chrome "#404040" :light "#808080" :outline "#000000")))
    (should (equal (lispm-ui-grey other #xDD) "#404040"))
    (should (equal (lispm-ui-grey other #xFF) "#808080"))
    (should (equal (lispm-ui-grey other #x00) "#000000"))))

(ert-deftest lispm-ui-test-palette-on-black ()
  "A theme on black has a chrome its controls' dark edges and outlines
stand out from, lifted toward its text; its content stays black, and a
theme light enough keeps the chrome its content gives."
  (let ((palette (lispm-ui-derive-palette "#000000" "#ffffff" "#989898" "#2fafff")))
    (should (equal (plist-get palette :content) "#000000"))
    (should (> (lispm-ui-luminance (plist-get palette :chrome))
               (+ (lispm-ui-luminance (plist-get palette :outline)) 0.05)))
    (should (> (lispm-ui-luminance (lispm-ui-grey palette #xEE))
               (+ (lispm-ui-luminance (lispm-ui-grey palette #x00)) 0.1))))
  (should (equal (plist-get (lispm-ui-derive-palette "#282a36" "#f8f8f2" "#6272a4" "#bd93f9") :chrome)
                 (lispm-ui-blend "#282a36" "#000000" 0.25)))
  ;; Colours a text terminal cannot resolve are left to it.
  (should (equal (lispm-ui--palette-ground "unspecified-bg" "#ffffff") "unspecified-bg")))

;;;; lispm-ui-look

(cl-defgeneric lispm-ui-test--drawn-by ()
  "Which method draws, for the look dispatch test."
  'classic)

(cl-defmethod lispm-ui-test--drawn-by (&context (lispm-ui-look (lispm-ui-look-family test-pc)))
  (list 'family (cl-call-next-method)))

(cl-defmethod lispm-ui-test--drawn-by (&context (lispm-ui-look (eql test-win)))
  (list 'own (cl-call-next-method)))

(ert-deftest lispm-ui-test-looks ()
  "A look is defined once, again replacing its properties; its title is
its own or its name; its family and metrics are read from it.  A look's
own method comes before its family's, which comes before the classic
default."
  (let ((lispm-ui-looks nil))
    (should (eq (lispm-ui-look-define 'test-win :title "Windows" :family 'test-pc
                                      :metrics '(:border 4))
                'test-win))
    (lispm-ui-look-define 'test-os2 :family 'test-pc :system-families '("Helv"))
    (lispm-ui-look-define 'test-win :title "Windows 3.2" :family 'test-pc :metrics '(:border 4))
    (should (equal (mapcar #'car lispm-ui-looks) '(test-win test-os2)))
    (should (equal (lispm-ui-look-title 'test-win) "Windows 3.2"))
    (should (equal (lispm-ui-look-title 'test-os2) "Test-Os2"))
    (should (eq (lispm-ui-look-family 'test-os2) 'test-pc))
    (should (= (lispm-ui-look-metric :border 'test-win) 4))
    (let ((lispm-ui-look 'test-os2))
      (should (equal (lispm-ui-look-families :system-families '("Default")) '("Helv")))
      (should (equal (lispm-ui-look-families :list-families '("Default")) '("Default")))
      (should (equal (lispm-ui-test--drawn-by) '(family classic))))
    (let ((lispm-ui-look 'test-win))
      (should (equal (lispm-ui-test--drawn-by) '(own (family classic)))))
    (let ((lispm-ui-look 'classic))
      (should (eq (lispm-ui-test--drawn-by) 'classic)))))

;;;; lispm-ui-text

(ert-deftest lispm-ui-test-text ()
  "Text is measured in its faces over a face beneath; fitted to a width,
it ends in an ellipsis in its first face once cut; a space is so wide, or
reaches so far from the left or the right."
  (should (= (lispm-ui-text-width "Hello") 5))
  (should (equal (lispm-ui-text-fit "Hello" 5) "Hello"))
  (let ((fitted (lispm-ui-text-fit (propertize "Hello, world" 'face 'bold) 6)))
    (should (equal fitted "Hello…"))
    (should (eq (get-text-property 5 'face fitted) 'bold)))
  (should (equal (lispm-ui-text-fit "ab cd" 4) "ab…"))
  (should (equal (get-text-property 0 'display (lispm-ui-text-space 7)) '(space :width (7))))
  (should (equal (get-text-property 0 'display (lispm-ui-text-space -2)) '(space :width (0))))
  (should (equal (get-text-property 0 'display (lispm-ui-text-to 40)) '(space :align-to (40))))
  (should (equal (get-text-property 0 'display (lispm-ui-text-to 8 t))
                 '(space :align-to (- right (8))))))

(ert-deftest lispm-ui-test-text-width-cache ()
  "Plain short strings memoize `lispm-ui-text-width' across identical state."
  (lispm-ui-text-width-clear-cache)
  (let ((calls 0)
        (lispm-ui-palette-generation 101))
    (cl-letf (((symbol-function 'string-pixel-width)
               (lambda (s) (setq calls (1+ calls)) (* 10 (length s)))))
      (should (= (lispm-ui-text-width "File" 'lispm-ui-title) 40))
      (should (= (lispm-ui-text-width "File" 'lispm-ui-title) 40))
      (should (= calls 1))
      ;; Propertized input bypasses plain cache and preserves per-span measurement.
      (should (= (lispm-ui-text-width (propertize "File" 'face 'bold) 'lispm-ui-title) 40))
      (should (= calls 2))
      ;; Palette generation change invalidates cleanly.
      (let ((lispm-ui-palette-generation 102))
        (should (= (lispm-ui-text-width "File" 'lispm-ui-title) 40))
        (should (= calls 3))))
    ;; Different `cl-letf' width function does not hit prior mock's cached entry.
    (cl-letf (((symbol-function 'string-pixel-width)
               (lambda (s) (* 20 (length s)))))
      (should (= (lispm-ui-text-width "File" 'lispm-ui-title) 80)))))

(ert-deftest lispm-ui-test-cjk-family ()
  "Chinese and Japanese are drawn in a family for the language spoken,
the first installed; another language takes Simplified Chinese's."
  (cl-letf (((symbol-function 'font-family-list)
             (lambda (&rest _) '("Noto Sans CJK JP" "PingFang SC" "Geneva"))))
    (let ((lispm-ui-language 'ja))
      (should (equal (lispm-ui-text-cjk-family) "Noto Sans CJK JP")))
    (let ((lispm-ui-language 'de))
      (should (equal (lispm-ui-text-cjk-family) "PingFang SC")))
    (let ((lispm-ui-language 'zh-Hant))
      (should-not (lispm-ui-text-cjk-family)))))

;;;; lispm-ui-draw

(ert-deftest lispm-ui-test-image-cache ()
  "An image is drawn once for its key in a palette, again in the next
palette, and apart for each look; eviction keeps recent hot images."
  (let ((lispm-ui--images (make-hash-table :test #'equal))
        (lispm-ui--images-lru (make-hash-table :test #'equal))
        (lispm-ui-palette-generation 1)
        (drawn 0))
    (cl-flet ((draw () (setq drawn (1+ drawn)) "<svg xmlns=\"http://www.w3.org/2000/svg\" width=\"2\" height=\"2\"/>"))
      (let ((image (lispm-ui-image '(dot 1) #'draw)))
        (should (eq (car image) 'image))
        (should (eq (lispm-ui-image '(dot 1) #'draw) image)))
      (should (= drawn 1))
      (setq lispm-ui-palette-generation 2)
      (lispm-ui-image '(dot 1) #'draw)
      (should (= drawn 2))
      (let ((lispm-ui-look 'classic)) (lispm-ui-look-image '(dot 1) #'draw))
      (let ((lispm-ui-look 'other)) (lispm-ui-look-image '(dot 1) #'draw))
      (should (= drawn 4))
      ;; Touch a filler key earlier than hot generation-2 entries so LRU evicts cold keys.
      (dotimes (i 520) (puthash (list 'filler i) t lispm-ui--images))
      (lispm-ui-image '(dot 2) #'draw)
      (should (= drawn 5))
      (should (<= (hash-table-count lispm-ui--images) 260))
      ;; Hot entries from the active generation survived partial eviction.
      (lispm-ui-image '(dot 1) #'draw)
      (let ((lispm-ui-look 'other)) (lispm-ui-look-image '(dot 1) #'draw))
      (should (= drawn 5)))))

(ert-deftest lispm-ui-test-sized-image-isolation ()
  "Resize-varying images use their own bounded cache without evicting `lispm-ui--images'."
  (let ((lispm-ui--images (make-hash-table :test #'equal))
        (lispm-ui--images-lru (make-hash-table :test #'equal))
        (lispm-ui--sized-images (make-hash-table :test #'equal))
        (lispm-ui--sized-images-lru (make-hash-table :test #'equal))
        (lispm-ui-sized-image-cache-limit 8)
        (lispm-ui-palette-generation 10)
        (drawn 0))
    (cl-flet ((draw () (setq drawn (1+ drawn)) "<svg xmlns=\"http://www.w3.org/2000/svg\" width=\"4\" height=\"4\"/>"))
      (let ((steady (lispm-ui-image 'steady-chrome #'draw)))
        (dotimes (w 20)
          (lispm-ui-sized-image (list 'strip w) #'draw))
        (should (eq (lispm-ui-image 'steady-chrome #'draw) steady))
        (should (<= (hash-table-count lispm-ui--sized-images) 8))
        (lispm-ui-image--evict-stale 11)
        (should (= (hash-table-count lispm-ui--images) 0))
        (should (= (hash-table-count lispm-ui--sized-images) 0))))))

(ert-deftest lispm-ui-test-svg-named-twice ()
  "An SVG an editor wrote, an attribute of its own named as one of SVG's
once the parser drops its namespace, is embedded with each attribute
once, its own first, so that the picture is still a document."
  (skip-unless (fboundp 'libxml-parse-xml-region))
  (let* ((lispm-ui--svg-doms (make-hash-table :test #'equal))
         (dom (lispm-ui-svg-dom nil (concat "<svg xmlns=\"http://www.w3.org/2000/svg\""
                                            " xmlns:inkscape=\"http://www.inkscape.org/namespaces/inkscape\""
                                            " version=\"1.1\" inkscape:version=\"0.48.4\" width=\"4\">"
                                            "<rect width=\"4\" height=\"4\"/></svg>")))
         (svg (svg-create 8 8)))
    (should (equal (seq-filter (lambda (attribute) (eq (car attribute) 'version)) (dom-attributes dom))
                   '((version . "1.1"))))
    (lispm-ui-svg-embed svg dom 0 0 8 8)
    (with-temp-buffer
      (svg-print svg)
      (should (= (how-many "version=" (point-min) (point-max)) 2))
      (should (libxml-parse-xml-region (point-min) (point-max))))))

(ert-deftest lispm-ui-test-svg-scaled ()
  "An SVG sized in pixels without a viewBox, embedded smaller or larger, is
scaled to fit, not cut; one of its own size, or with a viewBox, or sized
in other units, is embedded as it is."
  (skip-unless (fboundp 'libxml-parse-xml-region))
  (let ((lispm-ui--svg-doms (make-hash-table :test #'equal)))
    (cl-flet ((embedded (source width height)
                (let ((svg (svg-create 64 64)))
                  (lispm-ui-svg-embed svg (lispm-ui-svg-dom nil source) 0 0 width height)
                  (dom-attr (car (dom-children svg)) 'viewBox))))
      (should (equal (embedded "<svg xmlns=\"http://www.w3.org/2000/svg\" width=\"333\" height=\"233px\"/>" 64 64)
                     "0 0 333 233"))
      (should-not (embedded "<svg xmlns=\"http://www.w3.org/2000/svg\" width=\"16\" height=\"16\"/>" 16 16))
      (should (equal (embedded "<svg xmlns=\"http://www.w3.org/2000/svg\" width=\"40\" height=\"40\" viewBox=\"0 0 4 4\"/>" 64 64)
                     "0 0 4 4"))
      (should-not (embedded "<svg xmlns=\"http://www.w3.org/2000/svg\" width=\"10mm\" height=\"10mm\"/>" 64 64)))))

(defmacro lispm-ui-test--keeping-faces (faces &rest body)
  "Run BODY, then give FACES back the attributes they had before it."
  (declare (indent 1))
  `(let ((kept (mapcar (lambda (face) (cons face (copy-sequence (face-all-attributes face))))
                       ,faces)))
     (unwind-protect (progn ,@body)
       (pcase-dolist (`(,face . ,attributes) kept)
         (apply #'set-face-attribute face nil
                (apply #'append (mapcar (pcase-lambda (`(,key . ,value)) (list key value))
                                        attributes)))))))

(defun lispm-ui-test--text-fills (svg)
  "Return the text SVG holds, each piece with the colour it is drawn in."
  (mapcar (lambda (text) (cons (dom-text text) (dom-attr text 'fill)))
          (dom-by-tag svg 'text)))

(ert-deftest lispm-ui-test-svg-content-ink ()
  "Text is drawn in the ink it is given, not in the colour a palette gives
the face it is drawn in, nor in that face put on the text to measure it,
as a selected row's label is: a colour of the text's own holds, and the
face's is taken only without an ink."
  (lispm-ui-test--keeping-faces '(lispm-ui-list)
    (set-face-attribute 'lispm-ui-list nil :foreground "#123456")
    (cl-flet ((fills (content color)
                (let ((svg (svg-create 200 20)))
                  (lispm-ui-svg-content svg content 0 0 20 color 'lispm-ui-list)
                  (lispm-ui-test--text-fills svg))))
      (should (equal (fills "Ada" "#FFFFFF") '(("Ada" . "#FFFFFF"))))
      (should (equal (fills (propertize "Ada" 'face 'lispm-ui-list) "#FFFFFF") '(("Ada" . "#FFFFFF"))))
      (should (equal (fills (concat "Ada " (propertize "red" 'face '(:foreground "#FF0000"))) "#FFFFFF")
                     '(("Ada " . "#FFFFFF") ("red" . "#FF0000"))))
      (should (equal (fills "Ada" nil) '(("Ada" . "#123456")))))))

(ert-deftest lispm-ui-test-svg-content-bold-without-family ()
  "Bold text in faces naming no family, as in a plain Emacs, is weighed in
the default face's family: Emacs logs no invalid face attribute for it,
as it did, once a palette, for a family of nil."
  (let ((lispm-ui--svg-fonts (make-hash-table :test #'equal))
        (messages-buffer-name " *lispm-ui-test-messages*"))
    (unwind-protect
        (cl-letf (((symbol-function 'display-graphic-p) #'always))
          (lispm-ui-svg-content (svg-create 100 20) (propertize "Save" 'face 'bold)
                                0 0 20 "#000000" 'lispm-ui-list)
          (should-not (eq (gethash (list lispm-ui-palette-generation 'synthetic 'default)
                                   lispm-ui--svg-fonts 'none)
                          'none))
          (should-not (string-search "Invalid face attribute"
                                     (with-current-buffer (messages-buffer) (buffer-string)))))
      (when (get-buffer messages-buffer-name)
        (kill-buffer messages-buffer-name)))))

;;;; lispm-ui-raster

(defun lispm-ui-test--svg (string)
  "Return the SVG document STRING parsed."
  (with-temp-buffer
    (insert string)
    (libxml-parse-xml-region (point-min) (point-max))))

(ert-deftest lispm-ui-test-raster-rectangles ()
  "An icon of rectangles comes out pixel for pixel at its own size, and at
half its size each pixel the average of the four it stands for; what no
shape covers is clear."
  (skip-unless (fboundp 'libxml-parse-xml-region))
  (let ((dom (lispm-ui-test--svg
              "<svg xmlns=\"http://www.w3.org/2000/svg\" width=\"4\" height=\"4\" viewBox=\"0 0 4 4\">
                 <rect x=\"0\" y=\"0\" width=\"2\" height=\"2\" fill=\"#FF0000\"/>
                 <rect x=\"2\" y=\"0\" width=\"2\" height=\"1\" fill=\"#0000FF\"/>
                 <rect x=\"2\" y=\"1\" width=\"2\" height=\"1\" fill=\"#FFFFFF\"/>
                 <rect x=\"0\" y=\"2\" width=\"4\" height=\"2\" fill=\"#00FF00\" display=\"none\"/>
               </svg>")))
    (let ((pixels (lispm-ui-raster-dom dom 4)))
      (should (equal (aref pixels 0) ["#ff0000" "#ff0000" "#0000ff" "#0000ff"]))
      (should (equal (aref pixels 1) ["#ff0000" "#ff0000" "#ffffff" "#ffffff"]))
      (should (equal (aref pixels 2) [nil nil nil nil])))
    (let ((pixels (lispm-ui-raster-dom dom 2)))
      (should (equal (aref pixels 0) ["#ff0000" "#8080ff"]))
      (should (equal (aref pixels 1) [nil nil])))))

(ert-deftest lispm-ui-test-raster-crisp ()
  "An icon asking for crisp edges keeps its colours at half its size: each
pixel takes the colour covering most of the four it stands for, the
darker of two covering as much, so a pixel-wide outline survives, but
the lighter amid the darker, so what close outlines outline survives."
  (skip-unless (fboundp 'libxml-parse-xml-region))
  (let ((pixels (lispm-ui-raster-dom
                 (lispm-ui-test--svg
                  "<svg xmlns=\"http://www.w3.org/2000/svg\" width=\"4\" height=\"4\" viewBox=\"0 0 4 4\" shape-rendering=\"crispEdges\">
                     <rect x=\"0\" y=\"0\" width=\"2\" height=\"2\" fill=\"#000000\"/>
                     <rect x=\"1\" y=\"1\" width=\"1\" height=\"1\" fill=\"#FFFFFF\"/>
                     <rect x=\"2\" y=\"0\" width=\"2\" height=\"1\" fill=\"#0000FF\"/>
                     <rect x=\"2\" y=\"1\" width=\"2\" height=\"1\" fill=\"#FFFFFF\"/>
                   </svg>")
                 2)))
    (should (equal (aref pixels 0) ["#000000" "#0000ff"]))
    (should (equal (aref pixels 1) [nil nil])))
  (let ((pixels (lispm-ui-raster-dom
                 (lispm-ui-test--svg
                  "<svg xmlns=\"http://www.w3.org/2000/svg\" width=\"4\" height=\"4\" viewBox=\"0 0 4 4\" shape-rendering=\"crispEdges\">
                     <rect x=\"0\" y=\"0\" width=\"4\" height=\"4\" fill=\"#000000\"/>
                     <rect x=\"1\" y=\"0\" width=\"1\" height=\"2\" fill=\"#FFFFFF\"/>
                   </svg>")
                 2)))
    (should (equal (aref pixels 0) ["#ffffff" "#000000"]))))

(ert-deftest lispm-ui-test-raster-shapes ()
  "Paths are filled, their arcs followed; a circle is round; an outline
stays a pixel wide however small the icon, and one of no width is none."
  (skip-unless (fboundp 'libxml-parse-xml-region))
  (let ((pixels (lispm-ui-raster-dom
                 (lispm-ui-test--svg
                  "<svg xmlns=\"http://www.w3.org/2000/svg\" viewBox=\"0 0 8 8\">
                     <path d=\"M0 0H8L0 8Z\" fill=\"#000000\"/>
                   </svg>")
                 8)))
    ;; The upper left triangle: the corner in, the opposite corner out.
    (should (aref (aref pixels 0) 0))
    (should (aref (aref pixels 0) 6))
    (should-not (aref (aref pixels 7) 7)))
  (let ((pixels (lispm-ui-raster-dom
                 (lispm-ui-test--svg
                  "<svg xmlns=\"http://www.w3.org/2000/svg\" viewBox=\"0 0 8 8\">
                     <path d=\"M0 4A4 4 0 0 1 8 4A4 4 0 0 1 0 4Z\" style=\"fill:#0000ff\"/>
                   </svg>")
                 8)))
    (should (equal (aref (aref pixels 4) 4) "#0000ff"))
    (should (aref (aref pixels 0) 4))
    (should-not (aref (aref pixels 0) 0)))
  (cl-flet ((outlined (width)
              (lispm-ui-raster-dom
               (lispm-ui-test--svg
                (format "<svg xmlns=\"http://www.w3.org/2000/svg\" viewBox=\"0 0 64 64\">
                           <rect x=\"8\" y=\"8\" width=\"48\" height=\"48\" fill=\"none\"
                                 stroke=\"#000000\" stroke-width=\"%s\"/>
                         </svg>" width))
               8)))
    (should (equal (aref (aref (outlined "1") 1) 4) "#000000"))
    (should-not (aref (aref (outlined "0") 1) 4))))

(ert-deftest lispm-ui-test-text-picture ()
  "Pixels are drawn 2 by 4 a cell, in the block character and two of
their colours that draw them closest: one colour a blank on it, halves
the half blocks; what is clear keeps no colour where the character can
leave it so, and is the background where it cannot.  Darkened, every
colour is at half its brightness."
  (let* ((r "#ff0000") (b "#0000ff")
         (lines (lispm-ui-text-picture
                 (vector (vector r r r r nil nil r b nil nil)
                         (vector r r r r nil nil r b nil nil)
                         (vector r r nil nil b b r b nil nil)
                         (vector r r nil nil b b r b nil nil))
                 nil "#000000")))
    (should (equal (mapcar #'substring-no-properties lines) '(" ▀▄▌ ")))
    (should (equal (get-text-property 0 'face (car lines)) `(:background ,r)))
    (should (equal (get-text-property 1 'face (car lines)) `(:foreground ,r)))
    (should (equal (get-text-property 2 'face (car lines)) `(:foreground ,b)))
    (should (equal (get-text-property 3 'face (car lines)) `(:foreground ,r :background ,b)))
    (should-not (get-text-property 4 'face (car lines))))
  (let ((line (car (lispm-ui-text-picture
                    [["#00ff00" "#00ff00"] ["#00ff00" "#00ff00"] ["#00ff00" "#00ff00"] [nil nil]]
                    nil "#123456"))))
    (should (equal line "▂"))
    (should (equal (get-text-property 0 'face line) '(:foreground "#123456" :background "#00ff00"))))
  (should (equal (get-text-property 0 'face (car (lispm-ui-text-picture
                                                  [["#ff0000" "#ff0000"] ["#ff0000" "#ff0000"]
                                                   ["#ff0000" "#ff0000"] ["#ff0000" "#ff0000"]]
                                                  t)))
                 '(:background "#800000"))))

(ert-deftest lispm-ui-test-raster-png ()
  "Pixels make an opaque PNG: its chunks summed right, the pixels each a
square SCALE wide in the middle, the rest the background, clear pixels
too."
  (should (= (lispm-ui-raster--crc "IEND") #xAE426082))
  (let* ((png (lispm-ui-raster-png [["#ff0000" nil] [nil "#0000ff"]] 2 6 4 "#00ff00"))
         (data-at (string-search "IDAT" png))
         (length (string-to-number (mapconcat (lambda (byte) (format "%02x" byte))
                                              (substring png (- data-at 4) data-at) "")
                                   16))
         (raw (with-temp-buffer
                (set-buffer-multibyte nil)
                (insert (substring png (+ data-at 4) (+ data-at 4 length)))
                ;; An Emacs built without zlib has none of it.
                (and (fboundp 'zlib-available-p) (zlib-available-p)
                     (zlib-decompress-region (point-min) (point-max))
                     (buffer-string)))))
    (should (string-prefix-p "\x89PNG\r\n\x1a\n" png))
    (should-not (multibyte-string-p png))
    (should (equal (substring png 16 24) (unibyte-string 0 0 0 6 0 0 0 4)))
    (should (string-suffix-p (unibyte-string #xAE #x42 #x60 #x82) png))
    (when raw
      ;; Each row: no filter, then 6 pixels; the picture 4 by 4 from x 1.
      (should (= (length raw) (* 4 (1+ (* 3 6)))))
      (cl-flet ((pixel (x y) (let ((at (+ (* y 19) 1 (* 3 x)))) (append (substring raw at (+ at 3)) nil))))
        (should (equal (pixel 0 0) '(0 255 0)))
        (should (equal (pixel 1 0) '(255 0 0)))
        (should (equal (pixel 2 1) '(255 0 0)))
        (should (equal (pixel 3 0) '(0 255 0)))
        (should (equal (pixel 4 3) '(0 0 255)))
        (should (equal (pixel 5 3) '(0 255 0)))))))

(ert-deftest lispm-ui-test-text-compose ()
  "Pieces of text stand where they are put on blank lines as wide as asked,
cut at the right edge."
  (should (equal (lispm-ui-text-compose 8 3 '((0 2 "ab") (2 0 "x") (2 6 "long")))
                 '("  ab    " "        " "x     lo"))))

(ert-deftest lispm-ui-test-raster-icon-color ()
  "Where only a character's room is left, an icon is drawn in the colour it
is drawn in most, greys only where it has no other: the caution sign in
its yellow, the note in its white."
  (skip-unless (fboundp 'libxml-parse-xml-region))
  (should (equal (lispm-ui-raster-color (lispm-ui-raster (lispm-ui-icon-file 'caution) 16)) "#ffe863"))
  (should (equal (lispm-ui-raster-color (lispm-ui-raster (lispm-ui-icon-file 'note) 16)) "#ffffff"))
  (should-not (lispm-ui-raster (expand-file-name "no-such-icon.svg" lispm-ui-directory) 16))
  (should-not (lispm-ui-raster-color [[nil nil] [nil nil]])))

;;;; lispm-ui-icons

(ert-deftest lispm-ui-test-icon-file ()
  "An icon is found by its name: an absolute file name is itself; the
functions of `lispm-ui-icon-functions' are asked first, in turn; else it
is LispM UI's own, as the alerts' icons are."
  (let ((lispm-ui-icon-functions nil))
    (dolist (icon '(caution stop note))
      (should (file-readable-p (lispm-ui-icon-file icon)))
      (should (equal (lispm-ui-icon-file icon)
                     (expand-file-name (format "icons/%s.svg" icon) lispm-ui-directory))))
    (should (equal (lispm-ui-icon-file "/apps/ada/icon.png") "/apps/ada/icon.png"))
    (should (string-suffix-p "/emacs.svg" (lispm-ui-icon-file 'emacs)))
    (let ((lispm-ui-icon-functions
           (list (lambda (name) (and (equal name "folder") "/looks/folder.svg"))
                 (lambda (name) (and (member name '("folder" "trash")) "/os/trash.svg")))))
      (should (equal (lispm-ui-icon-file "folder") "/looks/folder.svg"))
      (should (equal (lispm-ui-icon-file "trash") "/os/trash.svg"))
      (should (equal (lispm-ui-icon-file 'caution)
                     (expand-file-name "icons/caution.svg" lispm-ui-directory)))
      (should (equal (lispm-ui-icon-file "/apps/ada/icon.png") "/apps/ada/icon.png")))
    (let ((lispm-ui-icon-functions (list (lambda (name) (and (equal name "document") "/os/document.svg"))))
          (data-directory "/nowhere/"))
      (should (equal (lispm-ui-icon-file 'emacs) "/os/document.svg")))))

(ert-deftest lispm-ui-test-icon-source ()
  "An icon drawn sixteen pixels a side is drawn from its own sixteen-pixel
drawing where it has one beside its thirty-two-pixel one."
  (let* ((directory (make-temp-file "lispm-ui-icons" t))
         (lispm-ui-icon-functions
          (list (lambda (name) (expand-file-name (format "%s.svg" name) directory)))))
    (unwind-protect
        (progn
          (dolist (file '("trash.svg" "trash-32.svg" "globe-32.svg"))
            (with-temp-file (expand-file-name file directory)
              (insert "<svg xmlns=\"http://www.w3.org/2000/svg\" width=\"16\" height=\"16\"/>")))
          (should (equal (lispm-ui--icon-source "trash-32" 16) (expand-file-name "trash.svg" directory)))
          (should (equal (lispm-ui--icon-source "trash-32" 32) (expand-file-name "trash-32.svg" directory)))
          (should (equal (lispm-ui--icon-source "globe-32" 16) (expand-file-name "globe-32.svg" directory)))
          (should (equal (lispm-ui--icon-source (expand-file-name "trash-32.svg" directory) 16)
                         (expand-file-name "trash.svg" directory))))
      (delete-directory directory t))))

(ert-deftest lispm-ui-test-icon ()
  "An icon is a string a sixteen-pixel image shows, kept for the next time,
or a blank as wide where images cannot be shown; in the list's face, so
that a button it sits in does not underline it."
  (let ((lispm-ui--icons (make-hash-table :test #'equal)))
    (cl-letf (((symbol-function 'display-images-p) (lambda (&rest _) (image-type-available-p 'svg))))
      (when (display-images-p)
        (let ((icon (lispm-ui-icon 'caution)))
          (should (equal icon " "))
          (should (eq (get-text-property 0 'face icon) 'lispm-ui-list))
          (should (eq (car (get-text-property 0 'display icon)) 'image))
          (should (equal (plist-get (cdr (get-text-property 0 'display icon)) :height) 16))
          (should (eq (get-text-property 0 'display (lispm-ui-icon 'caution))
                      (get-text-property 0 'display icon))))))
    (cl-letf (((symbol-function 'display-images-p) #'ignore))
      (should (equal (get-text-property 0 'display (lispm-ui-icon 'caution)) '(space :width (16)))))))

(ert-deftest lispm-ui-test-icon-fast-path-and-catalog ()
  "Repeated `lispm-ui-icon' hits skip `lispm-ui-icon-file' and file stat checks."
  (should (equal (plist-get (lispm-ui-icons-catalog-entry "search") :tty) "⌕"))
  (let ((lispm-ui-icons-catalog '(("custom-dyn" :tty "D"))))
    (should (equal (plist-get (lispm-ui-icons-catalog-entry 'custom-dyn) :tty) "D")))
  (let ((lispm-ui--icons (make-hash-table :test #'equal))
        (lispm-ui-current-palette (lispm-ui-derive-palette "#ffffff" "#111111" "#666666" "#2563eb"))
        (file-lookups 0))
    (lispm-ui-tokens--sync)
    (cl-letf* (((symbol-function 'lispm-ui-tty-p) (lambda (&optional _) nil))
               ((symbol-function 'display-images-p) (lambda (&rest _) t))
               (orig-file (symbol-function 'lispm-ui-icon-file))
               ((symbol-function 'lispm-ui-icon-file)
                (lambda (name) (setq file-lookups (1+ file-lookups)) (funcall orig-file name))))
      (let ((first (lispm-ui-icon 'search :size 16 :tint "#223344"))
            (second (lispm-ui-icon 'search :size 16 :tint "#223344")))
        (should (= file-lookups 1))
        (should (eq (get-text-property 0 'display first)
                    (get-text-property 0 'display second))))
      ;; Re-registering or look changes miss cleanly rather than serving stale icons.
      (let ((lispm-ui-look 'other))
        (lispm-ui-icon 'search :size 16 :tint "#223344")
        (should (= file-lookups 2)))
      (unwind-protect
          (progn
            (lispm-ui-icon-register 'fast-temp
                                    :svg "<svg viewBox=\"0 0 16 16\"><rect width=\"8\" height=\"8\"/></svg>")
            (let ((before (get-text-property 0 'display (lispm-ui-icon 'fast-temp))))
              (lispm-ui-icon-register 'fast-temp
                                      :svg "<svg viewBox=\"0 0 16 16\"><circle cx=\"8\" cy=\"8\" r=\"4\"/></svg>")
              (should-not (eq (get-text-property 0 'display (lispm-ui-icon 'fast-temp)) before))))
        (lispm-ui-icon-unregister 'fast-temp)))))

(ert-deftest lispm-ui-test-tty-text-icons ()
  "On a text terminal an icon is a character a cell wide: the entry of
`lispm-ui-text-icons' starting its name longest, else a dot; in the
colour the icon is drawn in most, where it can be drawn."
  (let ((lispm-ui-current-palette (apply #'lispm-ui-derive-palette lispm-ui-test--classic))
        (lispm-ui--icon-colors (make-hash-table :test #'equal)))
    (cl-letf (((symbol-function 'lispm-ui-tty-p) (lambda (&optional _) t)))
      (should (equal (lispm-ui-icon "folder-git-32") "▪"))
      (should (equal (lispm-ui-icon "document-lisp") "λ"))
      (should (equal (lispm-ui-icon "document-code") "▫"))
      (should (equal (lispm-ui-icon 'emacs) "◆"))
      (should (equal (lispm-ui-icon "/some/app/icon.svg") "·"))
      (should (eq (get-text-property 0 'face (lispm-ui-icon "/some/app/icon.svg")) 'lispm-ui-list))
      (when (fboundp 'libxml-parse-xml-region)
        (should (equal (lispm-ui-icon 'stop) "×"))
        (should (equal (get-text-property 0 'face (lispm-ui-icon 'stop))
                       '(:inherit lispm-ui-list :foreground "#ce3131")))))))

(ert-deftest lispm-ui-test-icon-picture ()
  "On a text terminal an icon can be drawn in block characters, eight
cells by four lines for sixteen pixels, darkened when selected; each is
drawn once.  One that is no SVG cannot be drawn."
  (skip-unless (fboundp 'libxml-parse-xml-region))
  (let ((lispm-ui--icon-pictures (make-hash-table :test #'equal)))
    (let ((picture (lispm-ui-icon-picture 'caution 16 nil "#DDDDDD")))
      (should (= (length picture) 4))
      (should (seq-every-p (lambda (line) (= (string-width line) 8)) picture))
      (should (eq (lispm-ui-icon-picture 'caution 16 nil "#DDDDDD") picture))
      (should-not (cl-every #'equal-including-properties
                            (lispm-ui-icon-picture 'caution 16 t "#DDDDDD") picture)))
    (should (equal (lispm-ui-text-size 16) '(8 . 4)))
    (should-not (lispm-ui-icon-picture "/apps/ada/icon.png" 16))))

;;;; lispm-ui-controls

(defmacro lispm-ui-test--with-controls (&rest body)
  "Run BODY in a buffer of its own, controls drawn in the classic palette."
  (declare (indent 0))
  `(let ((lispm-ui-current-palette (lispm-ui-derive-palette "#DDDDDD" "#000000" "#777777" "#6363CE"))
         (lispm-ui-palette-generation 1)
         (lispm-ui--images (make-hash-table :test #'equal)))
     (with-temp-buffer
       ,@body)))

(ert-deftest lispm-ui-test-controls-in-buffer ()
  "Controls inserted in a buffer are buttons Tab goes between, past a
disabled push button; the control point is on is drawn focused, the one
it left plain again."
  (lispm-ui-test--with-controls
    (let ((pressed nil))
      (lispm-ui-insert-push-button "OK" (lambda () (push 'ok pressed)) :default t)
      (insert " ")
      (lispm-ui-insert-push-button "No" #'ignore :disabled t)
      (insert " ")
      (lispm-ui-insert-radio-button "Red" t (lambda () (push 'red pressed)))
      (insert " ")
      (lispm-ui-insert-check-box "Bold" nil (lambda () (push 'bold pressed)))
      (goto-char (point-min))
      (should (button-at (point)))
      (should (equal (get-text-property (point) 'lispm-ui-label) "OK"))
      (let ((ok (point)))
        (should (equal (get-text-property ok 'display) (get-text-property ok 'lispm-ui-plain)))
        (lispm-ui-show-focus)
        (should (equal (get-text-property ok 'display) (get-text-property ok 'lispm-ui-focused)))
        (should (= lispm-ui-focus ok))
        (forward-button 1)
        ;; The disabled button is passed by.
        (should (string-prefix-p " Red" (buffer-substring (1+ (point)) (line-end-position))))
        (lispm-ui-show-focus)
        (should (equal (get-text-property ok 'display) (get-text-property ok 'lispm-ui-plain)))
        (should (equal (get-text-property (point) 'display) (get-text-property (point) 'lispm-ui-focused)))
        (push-button)
        (should (equal pressed '(red)))
        (forward-button 1)
        (push-button)
        (should (equal pressed '(bold red)))))))

(ert-deftest lispm-ui-test-push-from-keyboard ()
  "Return and Space press a push button, C-m being Return as the HHKB
types it: drawn pushed in for a button's blink, then plain again, its
action called."
  (should (eq (keymap-lookup lispm-ui-push-button-map "RET") #'lispm-ui-push))
  (should (eq (lookup-key lispm-ui-push-button-map (kbd "C-m")) #'lispm-ui-push))
  (should (eq (keymap-lookup lispm-ui-push-button-map "SPC") #'lispm-ui-push))
  (lispm-ui-test--with-controls
    (let ((pressed 0) (shown nil))
      (lispm-ui-insert-push-button "OK" (lambda () (setq pressed (1+ pressed))))
      (goto-char (point-min))
      (cl-letf (((symbol-function 'redisplay) #'ignore)
                ((symbol-function 'sit-for)
                 (lambda (seconds)
                   (push (list seconds (get-text-property (point-min) 'display)) shown))))
        (let ((last-input-event ?\r))
          (lispm-ui-push)))
      (should (= pressed 1))
      (should (equal shown (list (list (alist-get 'button lispm-ui-modal-flashes)
                                       (get-text-property (point-min) 'lispm-ui-pressed)))))
      (should (equal (get-text-property (point-min) 'display)
                     (get-text-property (point-min) 'lispm-ui-plain))))))

(ert-deftest lispm-ui-test-press-target-and-hold ()
  "A bar button held with `lispm-ui-press' sets `lispm-ui-pressed' on its
window while the mouse stays over it, ignores `switch-frame', area
prefixes and pointer jitter, and runs its command on the first click."
  (let* ((win (selected-window))
         (btn-str (propertize " " 'lispm-ui-target '(mode-line confirm)))
         (other-str (propertize " " 'lispm-ui-target '(mode-line cancel)))
         (on-pos (list win 'mode-line '(10 . 5) 0 (cons btn-str 0) nil))
         (off-pos (list win 'mode-line '(40 . 5) 0 (cons other-str 0) nil))
         (ran 0)
         (states nil))
    (cl-letf (((symbol-function 'redisplay)
               (lambda (&rest _)
                 (push (lispm-ui-pressed-p '(mode-line confirm) win) states))))
      (let ((unread-command-events
             (list (list 'switch-frame (selected-frame))
                   'mode-line
                   (list 'mouse-movement off-pos)
                   (list 'mouse-movement on-pos)
                   'mode-line
                   (list 'mouse-1 on-pos))))
        (lispm-ui-press on-pos (lispm-ui-same-target-p on-pos)
                        (lambda () (cl-incf ran))))
      (should (= ran 1))
      (should (equal (nreverse states) '(t nil t)))
      (should-not (lispm-ui-pressed-p '(mode-line confirm) win)))))

(ert-deftest lispm-ui-test-popup-in-buffer ()
  "A pop-up menu in a buffer asks with `lispm-ui-choose', its current
choice checked, forwarding point from the keyboard or the mouse event
from the pointer, and gives its action the value chosen; nothing when
none is."
  (lispm-ui-test--with-controls
    (let ((chosen nil)
          (asked nil)
          (answer '(blue))
          (mouse-ev (list 'down-mouse-1 (list (selected-window) 1 '(12 . 8) 0))))
      (lispm-ui-insert-popup-button "Red" '((red . "Red") (blue . "Blue"))
                                    (lambda (value) (push value chosen))
                                    :current 'red :help "Colour")
      (goto-char (point-min))
      (should (eq (get-text-property (point) 'keymap) lispm-ui-push-button-map))
      (let ((lispm-ui-choose-function (lambda (&rest args) (push args asked) answer)))
        (let ((last-input-event ?\r))
          (push-button))
        (setq answer nil)
        (let ((last-input-event mouse-ev))
          (push-button)))
      (should (equal chosen '(blue)))
      (should (equal (cadr asked) '(((red . "Red") (blue . "Blue")) red 1 "Colour")))
      (should (equal (car asked) (list '((red . "Red") (blue . "Blue")) 'red mouse-ev "Colour"))))))

(ert-deftest lispm-ui-test-controls-as-text ()
  "On a text terminal controls are text: a button between brackets, the
default one in the highlight; radio buttons and check boxes in
brackets; a group box's edges in lines; the focused control ringed in
the focus colour."
  (lispm-ui-test--with-controls
    (cl-letf (((symbol-function 'lispm-ui-tty-p) (lambda (&rest _) t)))
      (let ((button (get-text-property 0 'display (lispm-ui-push-button "OK" :default t))))
        (should (equal button "[ OK ]"))
        (should (equal (plist-get (get-text-property 1 'face button) :background)
                       (lispm-ui-color :highlight))))
      (should (equal (get-text-property 0 'display (lispm-ui-radio t)) "(•)"))
      (should (equal (get-text-property 0 'display (lispm-ui-check-box nil)) "[ ]"))
      (should (equal (get-text-property 0 'display (lispm-ui-list-check-box 'mixed)) "[-]"))
      (should (equal (get-text-property 0 'display (lispm-ui-popup-button "Red")) "[ Red ▾ ]"))
      (should (equal (lispm-ui-group-edge 12 "Box") "┌─ Box ────┐"))
      (should (equal (lispm-ui-group-edge 6 nil t) "└────┘"))
      (should (equal (lispm-ui-group-side 20) "│"))
      (let ((focused (lispm-ui-text-control "[x]" t)))
        (should (equal (plist-get (get-text-property 0 'face focused) :background)
                       (lispm-ui-color :focus)))))))

;;;; lispm-ui-list

(ert-deftest lispm-ui-test-list-header ()
  "A list's headings are as wide as their columns and the sort-direction
button; a disclosure triangle is an image, or a character on a text
terminal, pointing down when open."
  (lispm-ui-test--with-controls
    (let ((header (lispm-ui-draw-list-header lispm-ui-current-palette
                                             '(("Name" 150 nil 28) ("Date Modified" 96 t 6)))))
      (should (equal (dom-attr header 'width) 262))
      (should (equal (dom-attr header 'height) lispm-ui-list-header-height)))
    (should (eq (car (get-text-property 0 'display (lispm-ui-triangle t))) 'image))
    (cl-letf (((symbol-function 'lispm-ui-tty-p) (lambda (&rest _) t)))
      (should (equal (lispm-ui-triangle t) "▾"))
      (should (equal (lispm-ui-triangle nil) "▸")))))

;;;; lispm-ui-scroll

(ert-deftest lispm-ui-test-scroll-thumb ()
  "The thumb is as long as the share shown, and as far down as the start;
the arrows take the bar's bottom.  Everything shown, or a track too
short, has no thumb."
  (let ((arrows (1+ (* 2 lispm-ui-scroll-arrow))))
    (should-not (lispm-ui-scroll-thumb 400 1 1000 1 1000))
    (should-not (lispm-ui-scroll-thumb (+ 24 arrows) 1 2 1 100))
    (should (equal (lispm-ui-scroll-thumb (+ 300 arrows) 1 101 1 1001) '(0 . 30)))
    (pcase-let ((`(,top . ,length) (lispm-ui-scroll-thumb (+ 300 arrows) 901 1001 1 1001)))
      (should (= (+ top length) 300)))
    ;; A short thumb is never shorter than an arrow's box.
    (should (= (cdr (lispm-ui-scroll-thumb 400 1 2 1 100000)) 16))
    (let ((layout (lispm-ui-scroll-layout (+ 300 arrows))))
      (should (= (plist-get layout :track-length) 300))
      (should (= (plist-get layout :up) 300))
      (should (= (plist-get layout :down) (+ 300 lispm-ui-scroll-arrow))))))

(ert-deftest lispm-ui-test-scroll-bar-drawn-by-look ()
  "A scroll bar is drawn in the look in use: its own method, where it has
one, before the classic look's."
  (let ((palette (lispm-ui-derive-palette "#DDDDDD" "#000000" "#777777" "#6363CE"))
        (lispm-ui-looks nil))
    (lispm-ui-look-define 'test-flat :family 'test-flat)
    (cl-defmethod lispm-ui-scroll-layout (height &context (lispm-ui-look (lispm-ui-look-family test-flat)))
      (plist-put (cl-call-next-method) :track 16))
    (let ((lispm-ui-look 'test-flat))
      (should (= (plist-get (lispm-ui-scroll-layout 100) :track) 16)))
    (should (= (plist-get (lispm-ui-scroll-layout 100) :track) 0))
    (dolist (thumb '((40 . 30) nil))
      (dolist (active '(t nil))
        (let ((bar (lispm-ui-draw-scroll-bar palette 300 thumb active)))
          (should (equal (dom-attr bar 'width) lispm-ui-scroll-width))
          (should (equal (dom-attr bar 'height) 300)))))))

;;;; lispm-ui-window

(ert-deftest lispm-ui-test-title-layout ()
  "A short title sits in the middle of its bar, ridges either side, the
boxes spaced as Mac OS 9 spaced them; a title too wide is narrowed,
keeping ridges either side; a bar lacking boxes gives their room to the
title; margins stand the boxes nearest the ends that far in."
  (let* ((s lispm-ui-title-box-size)
         (margin lispm-ui-title-box-margin)
         (layout (lispm-ui-title-layout 600 100)))
    (should (= (plist-get layout :title) 100))
    (should (= (plist-get layout :label-x) 250))
    (should (= (plist-get layout :start) (+ 3 s)))
    (should (= (car (nth 0 (plist-get layout :ridges))) (+ 3 s 4)))
    (should (= (plist-get layout :end) (- 600 3 s 3 s)))
    (pcase-let* ((long (lispm-ui-title-layout 300 1000))
                 (`((,a . ,b) (,c . ,d)) (plist-get long :ridges)))
      (should (< (plist-get long :title) 300))
      (should (>= (- b a) 12))
      (should (>= (- d c) 12))
      (should (> (plist-get (lispm-ui-title-layout 300 1000 '(on nil nil)) :title)
                 (plist-get long :title))))
    (let ((dialog (lispm-ui-title-layout 448 100 '(nil nil nil))))
      (should (= (plist-get dialog :start) 0))
      (should (= (plist-get dialog :end) (- 448 margin)))
      (should (= (plist-get dialog :label-x) 174)))
    (let ((wide (lispm-ui-title-layout 600 100 nil '(12 . 15))))
      (should (equal (plist-get wide :margins) '(12 . 15)))
      (should (= (plist-get wide :start) (+ 12 s))))))

(ert-deftest lispm-ui-test-title-part ()
  "A stretch of title bar is as tall as a title bar; active, it is lit
along its top over the content's black line, and its label is drawn in
the titles' face; inactive, its label is in the muted colour of the
inactive title's face, which a dark theme's bar shows as it shows no
Mac OS 9 grey."
  (let* ((palette (lispm-ui-derive-palette "#DDDDDD" "#000000" "#777777" "#6363CE"))
         (active (lispm-ui-draw-title-part palette 200 :active t :ridges '((10 . 60)) :label "Choose"
                                           :label-x 80 :lead t :trail t))
         (inactive (lispm-ui-draw-title-part palette 200 :label "Choose" :label-x 80))
         (dark (apply #'lispm-ui-derive-palette lispm-ui-golden--dark)))
    (should (equal (dom-attr active 'height) lispm-ui-title-bar-height))
    (should (equal (dom-attr (car (dom-by-tag active 'text)) 'fill) (plist-get palette :text)))
    (should (equal (dom-attr (car (dom-by-tag inactive 'text)) 'fill) (plist-get palette :muted)))
    (should (equal (dom-attr (car (dom-by-tag (lispm-ui-draw-title-part dark 200 :label "Choose" :label-x 80)
                                              'text))
                             'fill)
                   (plist-get dark :muted)))
    (should (< (length (dom-by-tag inactive 'rect)) (length (dom-by-tag active 'rect))))))

;;;; lispm-ui-modal

(ert-deftest lispm-ui-test-modal-key-roles ()
  "Every role of a key in a modal panel has a key the HHKB types: C-i for
Tab, C-m for Return, C-[ and C-g for Escape, DEL for Back, and C-f, C-b,
C-n and C-p for the arrows, which stay as well."
  (should (eq (lispm-ui-modal-role ?\C-i) 'next))
  (should (eq (lispm-ui-modal-role 'backtab) 'previous))
  (should (eq (lispm-ui-modal-role ?\C-m) 'confirm))
  (should (eq (lispm-ui-modal-role ?\C-\[) 'cancel))
  (should (eq (lispm-ui-modal-role ?\C-g) 'cancel))
  (should (eq (lispm-ui-modal-role ?\M-.) 'cancel))
  (should (eq (lispm-ui-modal-role ?\d) 'back))
  (should (eq (lispm-ui-modal-role ?\s) 'press))
  (should (equal (mapcar #'lispm-ui-modal-step '(?\C-f ?\C-n tab right ?\C-b ?\C-p backtab up ?a))
                 '(1 1 1 1 -1 -1 -1 -1 nil)))
  (should-not (lispm-ui-modal-role ?a)))

(ert-deftest lispm-ui-test-modal-cycle ()
  "A focus ring wraps around; from no control it goes to the first or the
last, and it passes over the controls it is told to."
  (should (= (lispm-ui-modal-cycle 2 1 3) 0))
  (should (= (lispm-ui-modal-cycle 0 -1 3) 2))
  (should (= (lispm-ui-modal-cycle nil 1 3) 0))
  (should (= (lispm-ui-modal-cycle nil -1 3) 2))
  (should (= (lispm-ui-modal-cycle 1 4 6) 5))
  (should (= (lispm-ui-modal-cycle 0 1 4 (lambda (index) (/= index 1))) 2))
  (should-not (lispm-ui-modal-cycle 0 1 4 #'ignore))
  (should-not (lispm-ui-modal-cycle nil 1 0)))

(ert-deftest lispm-ui-test-modal-hit ()
  "A click is on a control when it lies in its rectangle, the left and top
edges in, the right and bottom out."
  (let ((layout '((a 10 10 20 10) (b 30 10 20 10) (c 0 0 0 0))))
    (should (eq (lispm-ui-modal-hit layout 10 10) 'a))
    (should (eq (lispm-ui-modal-hit layout 29 19) 'a))
    (should (eq (lispm-ui-modal-hit layout 30 10) 'b))
    (should-not (lispm-ui-modal-hit layout 50 10))
    (should-not (lispm-ui-modal-hit layout 20 20))
    (should-not (lispm-ui-modal-hit layout 0 0))
    (should-not (lispm-ui-modal-inside-p nil 0 0))))

(ert-deftest lispm-ui-test-modal-flash ()
  "A control chosen blinks for its kind's time: a button eight ticks, a
menu item three, drawn back as it was when asked."
  (let ((log nil))
    (cl-letf (((symbol-function 'sit-for) (lambda (seconds) (push (list 'wait seconds) log)))
              ((symbol-function 'redisplay) #'ignore))
      (lispm-ui-modal-flash 'button (lambda () (push 'pressed log)))
      (should (equal (reverse log) '(pressed (wait 0.133))))
      (setq log nil)
      (lispm-ui-modal-flash 'menu-item (lambda () (push 'off log)) (lambda () (push 'on log)))
      (should (equal (reverse log) '(off (wait 0.05) on))))))

(ert-deftest lispm-ui-test-modal-hold ()
  "A control held with the mouse is drawn pushed in only while the mouse
is over it, and chosen only when the button rises over it; Escape gives
up."
  (let ((draws nil))
    (cl-flet ((hold (events)
                (setq draws nil)
                (let ((unread-command-events events))
                  (lispm-ui-modal-hold (lambda (event) (eq (cadr event) 'on))
                                       (lambda (in) (push in draws))))))
      (should (hold '((mouse-movement off) (mouse-movement on) (mouse-1 on))))
      (should (equal (reverse draws) '(t nil t nil)))
      (should-not (hold '((mouse-movement off) (mouse-1 off))))
      (should (equal (reverse draws) '(t nil)))
      (should-not (hold '(escape)))
      (should (equal (reverse draws) '(t nil))))))

(ert-deftest lispm-ui-test-modal-moved-p ()
  "A move of the mouse by more than `double-click-fuzz' is a drag; less is
a hand's jitter in a click.  In a text terminal's cells, of which Emacs
reads the fuzz as eighths, a cell is a drag."
  (let ((double-click-fuzz 3))
    (should-not (lispm-ui-modal-moved-p '(3 . -3)))
    (should (lispm-ui-modal-moved-p '(4 . 0)))
    (should (lispm-ui-modal-moved-p '(0 . -4)))
    (should-not (lispm-ui-modal-moved-p nil))
    (should (lispm-ui-modal-moved-p '(1 . 0) t))
    (should (lispm-ui-modal-moved-p '(0 . -1) t))
    (should-not (lispm-ui-modal-moved-p '(0 . 0) t))
    (should-not (lispm-ui-modal-moved-p nil t)))
  (let ((double-click-fuzz 16))
    (should-not (lispm-ui-modal-moved-p '(2 . 0) t))
    (should (lispm-ui-modal-moved-p '(3 . 0) t))))

;;;; lispm-ui-popup, lispm-ui-alert

(defmacro lispm-ui-test--on-tty (&rest body)
  "Run BODY as on a text terminal, in a classic palette."
  (declare (indent 0))
  `(let ((lispm-ui-current-palette (apply #'lispm-ui-derive-palette lispm-ui-test--classic)))
     (cl-letf (((symbol-function 'lispm-ui-tty-p) (lambda (&optional _) t)))
       ,@body)))

(ert-deftest lispm-ui-test-popups-fall-back ()
  "Without a palette, or a display to pop up on, an alert asks in the
minibuffer, a letter a button, as LispM UI's alert does by default."
  (should (eq lispm-ui-alert-function #'lispm-ui-alert-default))
  (should-not (lispm-ui-popup-available-p))
  (let ((lispm-ui-current-palette (apply #'lispm-ui-derive-palette lispm-ui-test--classic)))
    (should-not (lispm-ui-popup-available-p)))
  (cl-letf (((symbol-function 'read-multiple-choice) (lambda (&rest _) '(?s "Save"))))
    (should (eq (lispm-ui-alert-default 'caution "Save?" '(("Cancel" cancel cancel)
                                                           ("Save" save default)))
                'save))
    (should (eq (lispm-ui-alert 'caution "Save?" '(("Cancel" cancel cancel) ("Save" save default)))
                'save))))

(ert-deftest lispm-ui-test-confirm-by-default ()
  "A question to agree to is an alert once LispM UI has a palette to draw
it in, or an interface draws alerts its own way; before, it is asked as
yes or no, as LispM UI asked before it drew alerts."
  (let ((asked nil))
    (cl-letf (((symbol-function 'yes-or-no-p) (lambda (prompt) (push (cons 'yes-or-no prompt) asked) t))
              ((symbol-function 'read-multiple-choice)
               (lambda (prompt choices &rest _) (push (cons 'choice prompt) asked) (cadr choices))))
      (let ((lispm-ui-current-palette nil))
        (should-not (lispm-ui--alert-shown-p))
        (should (lispm-ui-confirm "Delete Ada?" nil "Delete"))
        (should (equal (car asked) '(yes-or-no . "Delete Ada? "))))
      (let ((lispm-ui-current-palette (apply #'lispm-ui-derive-palette lispm-ui-test--classic)))
        (should (lispm-ui--alert-shown-p))
        ;; No display to pop up on: the alert itself asks in the minibuffer.
        (should (lispm-ui-confirm "Delete Ada?" nil "Delete"))
        (should (equal (car asked) '(choice . "Delete Ada?"))))
      (let ((lispm-ui-current-palette nil)
            (lispm-ui-alert-function (lambda (&rest _) t)))
        (should (lispm-ui--alert-shown-p)))
      (let ((lispm-ui-alert-function nil)
            (lispm-ui-current-palette (apply #'lispm-ui-derive-palette lispm-ui-test--classic)))
        (should-not (lispm-ui--alert-shown-p))))))

(ert-deftest lispm-ui-test-popup-holds-size ()
  "A popup frame keeps the size it was given as its font changes, when
Emacs sizes a frame anew to whole lines and columns of the new font, no
less than its window's minimum: the popup's buffer asks its window for a
line and a column, not four lines and ten columns, and has its frame
sized back."
  (with-temp-buffer
    (setq-local mode-line-format nil)
    (lispm-ui-popup-hold-size)
    (save-window-excursion
      (set-window-buffer nil (current-buffer))
      (should (= (window-min-size nil nil nil t) (frame-char-height)))
      (should (= (window-min-size nil t nil t) (frame-char-width)))))
  (let ((frame (selected-frame))
        (text '(80 . 25))
        (sized nil))
    (cl-letf (((symbol-function 'set-frame-size)
               (lambda (_frame width height &optional _pixelwise)
                 (push (cons width height) sized)
                 (setq text (cons width height))))
              ((symbol-function 'frame-text-width) (lambda (&optional _frame) (car text)))
              ((symbol-function 'frame-text-height) (lambda (&optional _frame) (cdr text))))
      (unwind-protect
          (progn
            ;; A frame `lispm-ui-popup-set-size' never sized is left alone.
            (lispm-ui-popup--keep-size (selected-window))
            (should-not sized)
            (lispm-ui-popup-set-size frame 256 24)
            (should (equal sized '((256 . 24))))
            ;; A larger font: Emacs made it whole columns, and four lines.
            (setq text '(288 . 76) sized nil)
            (lispm-ui-popup--keep-size (selected-window))
            (should (equal sized '((256 . 24))))
            (setq sized nil)
            (lispm-ui-popup--keep-size (selected-window))
            (should-not sized))
        (set-frame-parameter frame 'lispm-ui-popup-size nil)))))

(ert-deftest lispm-ui-test-alert-text ()
  "An alert shows its message, its detail and a button per choice, framed
as Mac OS 9 framed its alerts."
  (lispm-ui-test--with-faces-uncoloured
    (let* ((palette (apply #'lispm-ui-derive-palette lispm-ui-test--classic))
           (lispm-ui-current-palette palette)
           (buttons '(("Don’t Save" discard nil) ("Cancel" cancel cancel) ("Save" save default)))
           (svg (lispm-ui-draw-alert palette 'caution "Save?" "Changes will be lost."
                                     buttons nil nil))
           (texts (mapcar #'dom-text (dom-by-tag svg 'text))))
      (should (seq-find (lambda (text) (string-search "Save?" text)) texts))
      (should (seq-find (lambda (text) (string-search "Changes will be lost." text)) texts))
      (cl-flet ((at (x y) (lispm-ui-test--pixel svg x y))
                (color (key) (upcase (plist-get palette key)))
                (grey (level) (upcase (lispm-ui-grey palette level))))
        (should (equal (at 0 30) (color :alert)))
        (should (equal (at 1 30) (grey #xFF)))
        (should (equal (at 30 1) (grey #xFF)))
        (should (equal (at 50 40) (grey #xDD)))
        (should (equal (at (- lispm-ui-alert-width 2) 30) (grey #x99)))
        (should (equal (at (- lispm-ui-alert-width 1) 30) (color :alert-dark))))
      (when (fboundp 'libxml-parse-xml-region)
        ;; The caution sign, embedded.
        (should (dom-by-tag svg 'path))))))

(ert-deftest lispm-ui-test-alert-layout ()
  "Don't Save stands apart under the message; Cancel and the default button
stand at the right, ten pixels apart, the default's ring twelve pixels
from the edge."
  (let* ((lispm-ui-current-palette (apply #'lispm-ui-derive-palette lispm-ui-test--classic))
         (layout (lispm-ui-alert-layout
                  "Save changes to the document before closing?" nil
                  '(("Don’t Save" discard nil) ("Cancel" cancel cancel) ("Save" save default))))
         (buttons (plist-get layout :buttons))
         (w lispm-ui-alert-width))
    (should (equal (mapcar #'cadr buttons) '(discard cancel save)))
    (pcase-let ((`(,_ ,_ ,_ ,dont ,_ ,_) (nth 0 buttons))
                (`(,_ ,_ ,_ ,cancel ,_ ,cancel-width) (nth 1 buttons))
                (`(,_ ,_ ,_ ,save ,_ ,save-width) (nth 2 buttons)))
      (should (= dont (- lispm-ui-alert-text-x 4)))
      (should (= (+ save save-width 3) (- w 12)))
      (should (= (- (- save 3) (+ cancel cancel-width)) lispm-ui-alert-button-gap)))
    (cl-letf (((symbol-function 'lispm-ui-modal-over)
               (lambda (event _frame) (event-start event)))
              ((symbol-function 'frame-parameter) (lambda (&rest _) buttons)))
      (pcase-let ((`(,_ ,_ ,_ ,x ,y ,_) (nth 1 buttons)))
        (should (eq (lispm-ui-alert--button-at
                     (list 'mouse-1 (list (selected-window) 1 (cons (+ x 5) (+ y 5)) 0))
                     nil)
                    'cancel))))))

(ert-deftest lispm-ui-test-alert-widens-for-long-words ()
  "An alert whose buttons' words are too long for Mac OS 9's width, as in
German, is just wide enough for the button standing apart to keep clear
of Cancel; one whose words fit keeps the width."
  (let ((lispm-ui-current-palette (apply #'lispm-ui-derive-palette lispm-ui-test--classic)))
    (cl-letf (((symbol-function 'lispm-ui-push-button-width)
               (lambda (label) (+ 24 (* 6 (length label))))))
      (should-not (plist-get (lispm-ui-alert-layout
                              "Uninstall?" nil '(("Uninstall All" all nil) ("Cancel" cancel cancel)
                                                 ("Uninstall" item default)))
                             :width))
      (let* ((layout (lispm-ui-alert-layout
                      "„Test“ deinstallieren?" nil
                      '(("Alles deinstallieren" all nil) ("Abbrechen" cancel cancel)
                        ("Deinstallieren" item default))))
             (w (plist-get layout :width))
             (buttons (plist-get layout :buttons)))
        (should (> w lispm-ui-alert-width))
        (pcase-let ((`(,_ ,_ ,_ ,apart ,_ ,apart-width) (nth 0 buttons))
                    (`(,_ ,_ ,_ ,cancel ,_ ,_) (nth 1 buttons))
                    (`(,_ ,_ ,_ ,default ,_ ,default-width) (nth 2 buttons)))
          (should (= (- cancel (+ apart apart-width)) (* 2 lispm-ui-alert-button-gap)))
          (should (= (+ default default-width 3) (- w 12))))))))

(defmacro lispm-ui-test--with-alert-keys (&rest body)
  "Run BODY where `lispm-ui-alert-default' reads the events queued in
`unread-command-events', its popup drawn nowhere.  In BODY, `draws' holds
the (PRESSED FOCUSED) of each drawing, the latest first."
  (declare (indent 0))
  `(let ((draws nil))
     (cl-letf (((symbol-function 'lispm-ui-popup-available-p) (lambda () t))
               ((symbol-function 'lispm-ui-alert-open) (lambda (&rest _) 'alert))
               ((symbol-function 'lispm-ui-alert--draw)
                (lambda (_frame _icon _message _detail _buttons pressed focused)
                  (push (list pressed focused) draws)))
               ((symbol-function 'lispm-ui-popup-dispose) #'ignore)
               ((symbol-function 'sit-for) #'ignore)
               ((symbol-function 'redisplay) #'ignore))
       ,@body)))

(ert-deftest lispm-ui-test-alert-keys ()
  "An alert answers from the keyboard: Return presses its default button,
Escape its Cancel, or its default when it has none; Tab and Shift-Tab,
C-f and C-b move the focus ring from button to button, and Space presses
the button ringed; a button's own keys press it."
  (let ((buttons '(("Don’t Save" discard nil ?\M-d) ("Cancel" cancel cancel) ("Save" save default))))
    (lispm-ui-test--with-alert-keys
      (cl-flet ((answer (events &optional given)
                  (let ((unread-command-events events))
                    (lispm-ui-alert-default 'caution "Save?" (or given buttons)))))
        (should (eq (answer '(return)) 'save))
        (should (eq (answer '(?\r)) 'save))
        (should (eq (answer '(escape)) 'cancel))
        (should (eq (answer '(?\C-g)) 'cancel))
        (should (eq (answer '(escape) '(("OK" ok default))) 'ok))
        (should (eq (answer '(?\M-d)) 'discard))
        (should (eq (answer '(tab ?\s)) 'discard))
        (should (eq (answer '(tab tab ?\s)) 'cancel))
        (should (eq (answer '(?\C-f ?\C-f ?\C-f ?\s)) 'save))
        (should (eq (answer '(backtab ?\s)) 'save))
        (should (eq (answer '(?\C-b ?\C-b ?\s)) 'cancel))
        ;; Space with no button ringed presses nothing.
        (should (eq (answer '(?\s return)) 'save))
        ;; C-n and C-p ring the buttons as Tab and Shift-Tab do.
        (should (eq (answer '(?\C-n ?\s)) 'discard))
        (should (eq (answer '(?\C-p ?\s)) 'save))
        (should (eq (answer '(S-iso-lefttab ?\s)) 'save))))))

(ert-deftest lispm-ui-test-alert-fallback-keys ()
  "An alert asked in the minibuffer has a letter for each button, typed
without an input method: one of its label, else of its value's name,
as for labels in Chinese, else a digit.  It is asked there even from a
timer, where Emacs would pop up a dialog box."
  (should (equal (lispm-ui--alert-keys '(("Later" later cancel) ("Restart" restart default)))
                 '((?l "Later" later) (?r "Restart" restart))))
  (should (equal (lispm-ui--alert-keys '(("Save" save) ("Same" same)))
                 '((?s "Save" save) (?a "Same" same))))
  (should (equal (mapcar #'car (lispm-ui--alert-keys
                                '(("\u7a0d\u540e" later cancel) ("\u91cd\u65b0\u542f\u52a8" restart default))))
                 '(?l ?r)))
  (should (equal (mapcar #'car (lispm-ui--alert-keys '(("\u662f" 1) ("\u5426" 2))))
                 '(?1 ?2)))
  ;; Asked from a timer, as after an agent's turn, still in the
  ;; minibuffer, never in a dialog box.
  (let ((dialog 'unset))
    (cl-letf (((symbol-function 'read-multiple-choice)
               (lambda (_prompt choices &rest _) (setq dialog use-dialog-box) (cadr choices))))
      (let ((use-dialog-box t))
        (should (eq (lispm-ui--alert-in-minibuffer
                     "Restart?" '(("Later" later cancel) ("Restart" restart default)) nil 'later)
                    'restart))))
    (should-not dialog)))

(ert-deftest lispm-ui-test-tty-alert ()
  "On a text terminal an alert is laid out in cells: the default button at
the right, Cancel to its left, a button coming before Cancel standing
apart under the message, none overlapping, every line as wide."
  (lispm-ui-test--on-tty
    (let* ((buttons '(("Don’t Save" discard nil) ("Cancel" cancel cancel) ("Save" save default)))
           (layout (lispm-ui-alert--text-layout
                    "Save changes to the document “notes.org” before closing?"
                    "If you don’t save, your changes will be lost." buttons))
           (w (plist-get layout :width)))
      (pcase-let ((`((,_ discard ,_ ,dx ,_ ,dw) (,_ cancel ,_ ,cx ,_ ,cw) (,_ save ,_ ,sx ,_ ,sw))
                   (plist-get layout :buttons)))
        (should (= (+ sx sw) (- w 2)))
        (should (< (+ cx cw) sx))
        (should (= dx lispm-ui-alert--text-x))
        (should (< (+ dx dw) cx)))
      (let ((lines (split-string (lispm-ui-alert--text
                                  'caution "Save changes?" "Detail." buttons nil 'cancel)
                                 "\n")))
        (should (seq-every-p (lambda (line) (= (string-width line) lispm-ui-text-alert-width)) lines))
        (should (string-match-p "\\[ Save \\]" (car (last lines 2))))))))

(defun lispm-ui-test--pixel (svg x y)
  "Return the colour SVG paints the pixel at X, Y with, upcased, or nil.
Only rectangles count, the last painted over the pixel winning, as the
drawing functions draw their pixels as rectangles."
  (let ((color nil))
    (dolist (node (dom-children svg))
      (when (and (consp node) (eq (dom-tag node) 'rect))
        (let ((x0 (dom-attr node 'x)) (y0 (dom-attr node 'y))
              (fill (dom-attr node 'fill)))
          (when (and (numberp x0) (stringp fill) (not (equal fill "none"))
                     (<= x0 (+ x 0.5) (+ x0 (dom-attr node 'width)))
                     (<= y0 (+ y 0.5) (+ y0 (dom-attr node 'height))))
            (setq color (upcase fill))))))
    color))

;;;; lispm-ui-field

(defmacro lispm-ui-test--fields (&rest body)
  "Run BODY with a window's frame, ASKING, drawn inside another, and with
its field, FIELD, made: neither is a frame Emacs made, and FRAME's
minibuffer is FIELD's window once it has one.  `made' holds what
`make-frame' was given, `height' FIELD's pixel height, `placed' where
FIELD was put last, and `visible' whether it shows."
  (declare (indent 0))
  `(let ((lispm-ui-field--fields nil)
         (lispm-ui-field--before nil)
         (lispm-ui-field--echo-timer nil)
         (parameters '((asking . ((minibuffer . shared-mini)))))
         (height 15)
         (placed nil)
         (visible nil)
         (made nil)
         ;; Cleanup such as killing a buffer asks whether Emacs's own
         ;; windows are live; let it see them as Emacs does.
         (real-window-live-p (symbol-function 'window-live-p)))
     (cl-letf (((symbol-function 'make-frame)
                (lambda (params) (push params made) 'field))
               ((symbol-function 'frame-live-p)
                (lambda (frame) (and (memq frame '(asking field)) t)))
               ((symbol-function 'frame-parameter)
                (lambda (frame parameter)
                  (alist-get parameter (alist-get frame parameters))))
               ((symbol-function 'set-frame-parameter)
                (lambda (frame parameter value)
                  (setf (alist-get parameter (alist-get frame parameters)) value)))
               ((symbol-function 'modify-frame-parameters)
                (lambda (frame params)
                  (dolist (param params)
                    (setf (alist-get (car param) (alist-get frame parameters))
                          (cdr param)))))
               ((symbol-function 'frame-parent) (lambda (&rest _) 'asking))
               ((symbol-function 'frame-text-width) (lambda (&rest _) 402))
               ((symbol-function 'frame-char-height) (lambda (&rest _) 15))
               ((symbol-function 'frame-pixel-height)
                (lambda (frame) (if (eq frame 'field) height 300)))
               ((symbol-function 'minibuffer-window)
                (lambda (&optional frame)
                  (pcase (or frame 'asking)
                    ('field 'field-mini)
                    (asked (or (alist-get 'minibuffer (alist-get asked parameters))
                               'shared-mini)))))
               ((symbol-function 'window-frame)
                (lambda (window) (if (eq window 'field-mini) 'field 'asking)))
               ((symbol-function 'window-live-p)
                (lambda (window)
                  (or (eq window 'field-mini) (funcall real-window-live-p window))))
               ((symbol-function 'window-text-pixel-size) (lambda (&rest _) (cons 100 45)))
               ((symbol-function 'active-minibuffer-window) (lambda () nil))
               ((symbol-function 'selected-frame) (lambda () 'asking))
               ((symbol-function 'frame-visible-p) (lambda (&rest _) visible))
               ((symbol-function 'make-frame-visible) (lambda (&rest _) (setq visible t)))
               ((symbol-function 'make-frame-invisible) (lambda (&rest _) (setq visible nil)))
               ((symbol-function 'set-frame-width) (lambda (&rest _) nil))
               ((symbol-function 'set-frame-height)
                (lambda (frame value &rest _)
                  (when (eq frame 'field) (setq height value))))
               ((symbol-function 'set-frame-position)
                (lambda (frame x y) (when (eq frame 'field) (setq placed (list x y)))))
               ((symbol-function 'delete-frame) (lambda (&rest _) nil)))
       ,@body)))

(ert-deftest lispm-ui-test-field-is-a-child-frame-at-the-bottom ()
  "A frame drawn inside another reads from a field: a hidden,
minibuffer-only child frame of its own, as wide as it, which the frame
takes as its minibuffer window and which is kept as tall as what it
shows, at the frame's bottom; made twice, a frame has one field."
  (lispm-ui-test--fields
    (should-not (lispm-ui-field 'asking))
    (should (eq (lispm-ui-field-make 'asking) 'field))
    (should (= (length made) 1))
    (let ((params (car made)))
      (should (eq (alist-get 'parent-frame params) 'asking))
      (should (eq (alist-get 'minibuffer params) 'only))
      (should (eq (alist-get 'visibility params) nil))
      (should (equal (alist-get 'width params) '(text-pixels . 402))))
    (should (eq (lispm-ui-field 'asking) 'field))
    (should (lispm-ui-field-p 'field))
    (should-not (lispm-ui-field-p 'asking))
    ;; What it shows is 45 pixels: the field is that tall, at the bottom of
    ;; its frame.
    (should (= height 45))
    (should (equal placed '(0 255)))
    (should (eq (lispm-ui-field-make 'asking) 'field))
    (should (= (length made) 1))))

(ert-deftest lispm-ui-test-field-shows-and-hides ()
  "A field shows, as tall as what is read from it, and hides again; it is
never taller than `lispm-ui-field-max-lines', nor than the frame it is
under."
  (lispm-ui-test--fields
    (lispm-ui-field-make 'asking)
    (should-not visible)
    (lispm-ui-field-show 'asking)
    (should visible)
    (let ((lispm-ui-field-max-lines 2))
      (lispm-ui-field-show 'asking 5)
      (should (= height 30)))
    (lispm-ui-field-hide 'asking)
    (should-not visible)))

(ert-deftest lispm-ui-test-field-disposes ()
  "Disposed of, a field's frame is deleted and the frame it was the
minibuffer of reads from where it read before."
  (lispm-ui-test--fields
    (lispm-ui-field-make 'asking)
    (should (eq (frame-parameter 'asking 'minibuffer) 'field-mini))
    (lispm-ui-field-dispose 'asking)
    (should-not (lispm-ui-field 'asking))
    (should-not (lispm-ui-field-p 'field))
    (should (eq (frame-parameter 'asking 'minibuffer) 'shared-mini))
    (should-not (assq 'asking lispm-ui-field--before))))

(ert-deftest lispm-ui-test-field-takes-no-frame-with-a-minibuffer-of-its-own ()
  "A frame showing a minibuffer of its own cannot read in a field: Emacs
cannot change it, so no field is made and none is left behind."
  (lispm-ui-test--fields
    (setf (alist-get 'minibuffer (alist-get 'asking parameters)) nil)
    (cl-letf (((symbol-function 'minibuffer-window)
               (lambda (&optional _) 'asking-mini))
              ((symbol-function 'window-frame)
               (lambda (window) (if (eq window 'asking-mini) 'asking 'field))))
      (should-error (lispm-ui-field-make 'asking) :type 'user-error))
    (should-not made)
    (should-not (lispm-ui-field 'asking))))

(ert-deftest lispm-ui-test-field-echoes-a-message ()
  "A message meant for a frame with a field shows in it for
`lispm-ui-field-echo-seconds', a field as tall as the message's lines; a
frame without one shows its message as Emacs does, and so the function
returns nil either way, for Emacs to show it."
  (lispm-ui-test--fields
    (should-not (lispm-ui-field-echo "Nothing asks"))
    (should-not visible)
    (lispm-ui-field-make 'asking)
    (should-not (lispm-ui-field-echo "Your move?"))
    (should visible)
    (should (= height 15))
    (should (timerp lispm-ui-field--echo-timer))
    (cancel-timer lispm-ui-field--echo-timer)
    (setq lispm-ui-field--echo-timer nil)
    (should-not (lispm-ui-field-echo "One\ntwo\nthree"))
    (should (= height 45))))

(ert-deftest lispm-ui-test-field-setup ()
  "What is read from a frame with a field shows in that field, as tall as
what it shows, and is kept so as what it shows changes."
  (lispm-ui-test--fields
    (lispm-ui-field-make 'asking)
    (with-temp-buffer
      (lispm-ui-field-setup))
    (should visible)
    (should (= height 45))))

(ert-deftest lispm-ui-test-field-arranges-messages-and-reads ()
  "Turned on, messages and what is read are shown in fields; turned off,
they are Emacs's again."
  (let ((set-message-functions nil)
        (minibuffer-setup-hook nil)
        (minibuffer-exit-hook nil))
    (lispm-ui-field-enable)
    (lispm-ui-field-enable)
    (should (eq (car set-message-functions) #'lispm-ui-field-echo))
    (should (= (length set-message-functions) 1))
    (should (memq #'lispm-ui-field-setup minibuffer-setup-hook))
    (should (memq #'lispm-ui-field-exit minibuffer-exit-hook))
    (should (= (length minibuffer-setup-hook) 1))
    (lispm-ui-field-disable)
    (should-not set-message-functions)
    (should-not minibuffer-setup-hook)
    (should-not minibuffer-exit-hook)))

;;;; lispm-ui-menu

(defconst lispm-ui-test--dark '("#282a36" "#f8f8f2" "#6272a4" "#bd93f9")
  "The colours a dark theme gives a palette.")

(ert-deftest lispm-ui-test-modal-typed-p ()
  "A character or a function key was typed; a mouse event was not, nor the
symbol of the part of the frame one comes over."
  (should (lispm-ui-modal-typed-p ?a))
  (should (lispm-ui-modal-typed-p 'return))
  (should (lispm-ui-modal-typed-p 'f10))
  (should-not (lispm-ui-modal-typed-p 'mode-line))
  (should-not (lispm-ui-modal-typed-p '(mouse-1 nil)))
  (should-not (lispm-ui-modal-typed-p nil)))

(ert-deftest lispm-ui-test-menu-falls-back ()
  "Without a palette, or a display to pop up on, a menu asks in the
minibuffer, its submenus' items after their labels, and runs what is
chosen; choices are read there too, as LispM UI reads them by default."
  (should (eq lispm-ui-choose-function #'lispm-ui-choose-default))
  (let ((ran nil) (offered nil))
    (cl-letf (((symbol-function 'completing-read)
               (lambda (_prompt choices &rest _) (setq offered (mapcar #'car choices)) "More › Two")))
      (should (equal (plist-get (lispm-ui-menu `((:label "One" :action ignore)
                                                 (:label "Off" :action ignore :enabled nil)
                                                 separator
                                                 (:label "More" :submenu ((:label "Two" :action ,(lambda () (setq ran t)))))))
                                :label)
                     "Two"))
      (should ran)
      (should (equal offered '("One" "More › Two")))))
  (cl-letf (((symbol-function 'completing-read) (lambda (&rest _) "Big")))
    (should (equal (lispm-ui-choose '((small . "Small") (big . "Big")) 'small) '(big)))))

(ert-deftest lispm-ui-test-choose-in-a-menu ()
  "Where a menu can be drawn, choices are its items, the current one
checked, opened under the place they are chosen for; the item chosen
gives its value, child-frame offsets are translated to the top or bound
parent frame, top-clipped rows adjust their drop, and nil point
positions fall back to the mouse position."
  (let ((offered nil)
        (parent-saw nil)
        (vis-result t)
        (posn-result 'posn-42))
    (cl-letf (((symbol-function 'lispm-ui-popup-available-p) (lambda () t))
              ((symbol-function 'lispm-ui-menu-choose)
               (lambda (items &rest place)
                 (setq offered (cons items place)
                       parent-saw lispm-ui-menu-parent)
                 (nth 1 items))))
      (with-temp-buffer
        (should (equal (lispm-ui-choose-default '((small . "Small") (big . "Big")) 'small) '(big)))
        (should (equal (car offered) '((:label "Small" :value small :checked t)
                                       (:label "Big" :value big :checked nil)))))
      (cl-letf (((symbol-function 'window-frame) (lambda (_w) 'inner-frame))
                ((symbol-function 'framep) (lambda (f) (memq f '(inner-frame outer-frame screen-frame))))
                ((symbol-function 'frame-live-p) (lambda (f) (memq f '(inner-frame outer-frame screen-frame))))
                ((symbol-function 'frame-parent)
                 (lambda (f)
                   (pcase f
                     ('inner-frame 'outer-frame)
                     ('outer-frame 'screen-frame))))
                ((symbol-function 'frame-position)
                 (lambda (f)
                   (pcase f
                     ('inner-frame '(10 . 24))
                     ('outer-frame '(100 . 200))
                     (_ '(0 . 0)))))
                ((symbol-function 'window-inside-pixel-edges) (lambda (_w) '(4 6 300 400)))
                ((symbol-function 'pos-visible-in-window-p) (lambda (pt _w &optional _p) (and (eql pt 42) vis-result)))
                ((symbol-function 'posn-at-point) (lambda (pt _w) (and (eql pt 42) posn-result)))
                ((symbol-function 'posn-x-y)
                 (lambda (p)
                   (pcase p
                     ('posn-42 '(15 . 30))
                     (_ '(50 . 60))))))
        (with-temp-buffer
          ;; Unbound parent walks up to top-level screen-frame.
          (let ((lispm-ui-menu-parent nil))
            (lispm-ui-choose-default '((small . "Small") (big . "Big")) 'small 42)
            (should (eq parent-saw 'screen-frame))
            (should (equal (cdr offered) (list (+ 10 100 4 15)
                                               (+ 24 200 6 30 lispm-ui-button-height)))))
          ;; Explicitly bound ancestor frame still translates descendant offsets.
          (let ((lispm-ui-menu-parent 'screen-frame))
            (lispm-ui-choose-default '((small . "Small") (big . "Big")) 'small 42)
            (should (eq parent-saw 'screen-frame))
            (should (equal (cdr offered) (list (+ 10 100 4 15)
                                               (+ 24 200 6 30 lispm-ui-button-height)))))
          ;; Partially top-clipped row (rtop = 8) subtracts clipped pixels from button height.
          (setq vis-result '(15 0 8 0 12 0))
          (let ((lispm-ui-menu-parent nil))
            (lispm-ui-choose-default '((small . "Small") (big . "Big")) 'small 42)
            (should (equal (cdr offered) (list (+ 10 100 4 15)
                                               (+ 24 200 6 30 (- lispm-ui-button-height 8))))))
          ;; When posn-at-point returns nil despite non-nil visibility, fall back to mouse event start.
          (setq posn-result nil)
          (let ((lispm-ui-menu-parent nil)
                (mouse-ev (list 'down-mouse-1 (list (selected-window) 42 '(50 . 60) 0))))
            (lispm-ui-choose-default '((small . "Small") (big . "Big")) 'small mouse-ev)
            (should (equal (cdr offered) (list (+ 10 100 4 50)
                                               (+ 24 200 6 60)))))))
      (cl-letf (((symbol-function 'lispm-ui-menu-choose) #'ignore))
        (should-not (lispm-ui-choose-default '((small . "Small")) nil))))))

(defmacro lispm-ui-test--with-menu-keys (&rest body)
  "Run BODY where menus read the events queued in `unread-command-events',
drawn nowhere.  In BODY, `opened' lists the items of each level opened,
the latest first."
  (declare (indent 0))
  `(let ((opened nil))
     (cl-letf (((symbol-function 'lispm-ui-menu--level)
                (lambda (items x y &optional _align)
                  (push items opened)
                  (list :frame nil :items items :width 100 :highlight nil :x (or x 0) :y (or y 0))))
               ((symbol-function 'lispm-ui-menu--draw-level) #'ignore)
               ((symbol-function 'lispm-ui-popup-dispose) #'ignore)
               ((symbol-function 'sit-for) #'ignore)
               ((symbol-function 'redisplay) #'ignore))
       ,@body)))

(ert-deftest lispm-ui-test-menu-keys-choose ()
  "A menu is walked from the keyboard: opened from it, it starts on its
first item; C-n and C-p pass over separators and what cannot be chosen;
a letter goes to the item it starts; C-f enters the submenu of the item
it is on, as Return does, and C-b leaves it; Return chooses, Escape and
C-g cancel.  Walking the menu bar, C-b and C-f at the top level step to
the menus beside it."
  (let ((items '((:label "Undo" :action ignore) separator (:label "Cut" :action ignore :enabled nil)
                 (:label "Paste" :action ignore)
                 (:label "More" :submenu ((:label "Inner" :action ignore) (:label "Other" :action ignore))))))
    (lispm-ui-test--with-menu-keys
      (cl-flet ((choose (events)
                  (let ((unread-command-events events)
                        (last-input-event ?\C-c))
                    (plist-get (lispm-ui-menu-choose items 0 0) :label))))
        (should (equal (choose '(return)) "Undo"))
        (should (equal (choose '(?\C-n return)) "Paste"))
        (should (equal (choose '(?\C-n ?\C-n ?\C-n return)) "Undo"))
        ;; Return on an item holding a submenu enters it.
        (should (equal (choose '(?\C-p return return)) "Inner"))
        (should (equal (choose '(?p return)) "Paste"))
        (should (equal (choose '(?m ?\C-f return)) "Inner"))
        (should (equal (choose '(?m ?\C-f ?\C-n return)) "Other"))
        (should (equal (choose '(?m ?\C-f ?\C-b ?\C-p return)) "Paste"))
        (should (equal (choose '(?m return return)) "Inner"))
        (should-not (choose '(escape)))
        (should-not (choose '(?\C-g)))
        (let ((lispm-ui-menu-bar-step t))
          (should (eql (catch 'lispm-ui-menu-bar-step (choose '(?\C-b))) -1))
          (should (eql (catch 'lispm-ui-menu-bar-step (choose '(?\C-f))) 1))
          (should (equal (catch 'lispm-ui-menu-bar-step (choose '(?m ?\C-f return))) "Inner")))))))

(ert-deftest lispm-ui-test-menu-runs-the-item ()
  "A menu runs the action of the item chosen, a command interactively, as
a menu of its own, not a step of a menu bar walk."
  (let ((ran nil))
    (lispm-ui-test--with-menu-keys
      (cl-letf (((symbol-function 'lispm-ui-popup-available-p) (lambda () t)))
        (let ((unread-command-events '(return))
              (last-input-event ?\C-c)
              (lispm-ui-menu-bar-step t)
              (lispm-ui-menu-small t))
          (lispm-ui-menu `((:label "Go" :action ,(lambda () (setq ran (list lispm-ui-menu-bar-step
                                                                            lispm-ui-menu-small))))))
          (should (equal ran '(nil nil))))))))

(ert-deftest lispm-ui-test-menu-text ()
  "A menu is drawn as Mac OS 9's: lit and shaded edges, items sixteen pixels
tall, separators engraved, checks marked, the item under the mouse in the
variation colour, disabled items greyed."
  (lispm-ui-test--with-faces-uncoloured
    (let* ((palette (apply #'lispm-ui-derive-palette lispm-ui-test--classic))
           (lispm-ui-current-palette palette)
           (items '((:label "One" :action ignore :checked t)
                    separator
                    (:label "Two" :action ignore :enabled nil)
                    (:label "Three" :action ignore)
                    (:label "More" :submenu (( :label "Four" :action ignore)))))
           (svg (lispm-ui-draw-menu palette items 200 3))
           (texts (dom-by-tag svg 'text)))
      (should (equal (car (lispm-ui-menu--rows items)) '(0 16 22 38 54)))
      (should (equal (lispm-ui-test--size svg) '(200 . 70)))
      (cl-flet ((at (x y) (lispm-ui-test--pixel svg x y))
                (ink (label) (dom-attr (seq-find (lambda (text) (string-search label (dom-text text))) texts)
                                       'fill))
                (color (key) (upcase (plist-get palette key)))
                (grey (level) (upcase (lispm-ui-grey palette level))))
        (should (equal (at 50 0) (grey #xFF)))
        (should (equal (at 0 8) (grey #xFF)))
        (should (equal (at 199 8) (grey #x99)))
        (should (equal (at 50 69) (grey #x99)))
        ;; The separator, engraved across the whole width.
        (should (equal (at 0 18) (grey #x88)))
        (should (equal (at 199 19) (grey #xFF)))
        ;; Three, under the mouse.
        (should (equal (at 50 45) (color :highlight)))
        (should (equal (at 0 45) (color :thumb-dark)))
        (should (equal (at 199 45) (color :highlight-dark)))
        (should (equal (upcase (ink "Three")) (color :highlight-text)))
        (should (equal (upcase (ink "Two")) (color :dim)))
        ;; SVG text carries non-ASCII characters as references.
        (should (ink (format "&#%d;" ?✓)))
        ;; More's submenu triangle.
        (should (equal (at 190 61) "#000000")))
      ;; The item under a y.
      (should (= (lispm-ui-menu--index-at items 40) 3))
      (should-not (lispm-ui-menu--index-at items 18))
      (should-not (lispm-ui-menu--index-at items 25))
      ;; Moving down from One skips the separator and the disabled Two.
      (should (= (lispm-ui-menu--step items 0 1) 3))
      (should (= (lispm-ui-menu--step items 3 1) 4))
      ;; A dark theme greys disabled items in its own dim colour.
      (let* ((dracula (apply #'lispm-ui-derive-palette lispm-ui-test--dark))
             (dark (lispm-ui-draw-menu dracula items 200 nil)))
        (should (equal (dom-attr (seq-find (lambda (text) (string-search "Two" (dom-text text)))
                                           (dom-by-tag dark 'text))
                                 'fill)
                       (plist-get dracula :dim)))))))

(ert-deftest lispm-ui-test-small-menu ()
  "A small menu, as the Control Strip's, has items 13 pixels tall in the
small system font, labels 15 pixels in."
  (lispm-ui-test--with-faces-uncoloured
    (let* ((palette (apply #'lispm-ui-derive-palette lispm-ui-test--classic))
           (lispm-ui-current-palette palette)
           (lispm-ui-menu-small t)
           (items '((:label "One" :action ignore) (:label "Two" :action ignore)))
           (svg (lispm-ui-draw-menu palette items 100 1)))
      (should (equal (lispm-ui-test--size svg) '(100 . 26)))
      (should (equal (lispm-ui-test--pixel svg 50 20) (upcase (plist-get palette :highlight))))
      (should (= (lispm-ui-menu--width items)
                 (+ 15 (lispm-ui-text-width "Two" 'lispm-ui-small) 11)))
      (should (seq-every-p (lambda (text) (= (dom-attr text 'x) 15))
                           (seq-remove (lambda (text) (string-search "&#" (dom-text text)))
                                       (dom-by-tag svg 'text)))))))

(ert-deftest lispm-ui-test-menu-icons ()
  "A menu whose items have icons shows each before its label, as Mac OS 9's
Apple menu did: the labels move over to make room."
  (let* ((palette (apply #'lispm-ui-derive-palette lispm-ui-test--classic))
         (lispm-ui-current-palette palette)
         (icon `(image :type png :data ,(base64-decode-string "iVBORw0KGgo=")))
         (items `((:label "Blocker" :action ignore :icon ,icon) (:label "Store" :action ignore)))
         (svg (lispm-ui-draw-menu palette items 200 nil))
         (images (dom-by-tag svg 'image)))
    (should (= (length images) 1))
    (should (= (dom-attr (car images) 'x) (lispm-ui-menu--label-x)))
    (should (seq-every-p (lambda (text) (= (dom-attr text 'x) (+ (lispm-ui-menu--label-x) 20)))
                         (dom-by-tag svg 'text)))
    (should (= (lispm-ui-menu--width items)
               (+ 20 (lispm-ui-menu--width (mapcar (lambda (item) (plist-put (copy-sequence item) :icon nil))
                                                   items)))))))

(ert-deftest lispm-ui-test-menu-highlighted-ink ()
  "The item under the mouse is drawn, its check mark and key too, in the
highlight's text colour, though the palette colours the items' face in
its text colour, as the other items are drawn."
  (lispm-ui-test--keeping-faces '(lispm-ui-menu-item lispm-ui-menu-item-highlight
                                  lispm-ui-menu-item-disabled)
    (let* ((palette (apply #'lispm-ui-derive-palette lispm-ui-test--classic))
           (lispm-ui-current-palette palette)
           (lit (plist-get palette :highlight-text))
           (text (plist-get palette :text)))
      (lispm-ui-menu--apply-faces)
      (should-not (equal lit text))
      ;; The check mark, the label and the key of the first, the label of
      ;; the second.
      (should (equal (mapcar #'cdr (lispm-ui-test--text-fills
                                    (lispm-ui-draw-menu palette '((:label "Open" :action ignore :checked t :key "C-o")
                                                                  (:label "Close" :action ignore))
                                                        120 0)))
                     (list lit lit lit text))))))

(ert-deftest lispm-ui-test-submenu-turns-at-the-edge ()
  "A submenu opens beside its item, or on the menu's left when the right
has no room, as Mac OS 9's did at the screen's edge."
  (let* ((lispm-ui-current-palette (apply #'lispm-ui-derive-palette lispm-ui-test--classic))
         (items '((:label "One" :action ignore) (:label "More" :submenu ((:label "Two" :action ignore)))))
         (submenu (lispm-ui-menu--submenu (nth 1 items)))
         (level (list :items items :x 100 :y 20 :width 80))
         (width (lispm-ui-menu--width submenu)))
    (should (equal (lispm-ui-menu--submenu-place level 1 submenu 1000) '(178 35 nil)))
    (should (equal (lispm-ui-menu--submenu-place level 1 submenu (+ 178 width 1)) '(102 35 right)))))

(ert-deftest lispm-ui-test-menu-keys ()
  "Key equivalents are keyboard sequences only."
  (should (lispm-ui-menu-keyboard-p (kbd "C-c a l")))
  (should-not (lispm-ui-menu-keyboard-p [C-M-drag-mouse-1]))
  (should-not (lispm-ui-menu-keyboard-p [menu-bar file open])))

(ert-deftest lispm-ui-test-menu-typed-keys ()
  "Menus are walked from the keyboard: a typed letter goes to the next
enabled item it starts, and the keys shown beside items can be typed:
no function keys, and no Super keys where no key is Super."
  (let ((items '((:label "Undo" :action ignore) separator (:label "Paste" :action ignore)
                 (:label "Print" :action ignore :enabled nil)
                 (:label " paste again" :action ignore))))
    (should (= (lispm-ui-menu--item-starting items nil ?p) 2))
    (should (= (lispm-ui-menu--item-starting items 2 ?P) 4))
    (should (= (lispm-ui-menu--item-starting items 4 ?p) 2))
    (should-not (lispm-ui-menu--item-starting items nil ?z)))
  (should (lispm-ui-menu-keyboard-p (kbd "C-x h")))
  (should (lispm-ui-menu-keyboard-p (kbd "M-RET")))
  (should-not (lispm-ui-menu-keyboard-p (kbd "<f10>")))
  (should-not (lispm-ui-menu-keyboard-p (kbd "<open>")))
  (should-not (lispm-ui-menu-keyboard-p (kbd "M-<down>")))
  (should-not (lispm-ui-menu-keyboard-p (kbd "<mouse-1>")))
  (let ((window-system 'ns) (ns-command-modifier 'meta) (ns-alternate-modifier 'none))
    (should-not (lispm-ui-menu-keyboard-p (kbd "s-a"))))
  (should (lispm-ui-menu-keyboard-p (kbd "M-c"))))

(ert-deftest lispm-ui-test-tty-menu ()
  "On a text terminal a menu is text, a line an item as wide as the menu: a
check mark before the checked, the key equivalent flush right, a rule
for a separator; the item highlighted and those disabled in their faces."
  (lispm-ui-test--on-tty
    (let* ((items `((:label "Open" :action ,(lambda () nil) :key "C-x C-f")
                    separator
                    (:label "Saved" :action ,(lambda () nil) :checked t)
                    (:label "Gone" :enabled nil)))
           (lines (split-string (lispm-ui-menu--text items 24 0) "\n")))
      (should (= (length lines) 4))
      (should (seq-every-p (lambda (line) (= (string-width line) 24)) lines))
      (should (string-match-p "\\`  Open +C-x C-f \\'" (nth 0 lines)))
      (should (equal (substring-no-properties (nth 1 lines)) (make-string 24 ?─)))
      (should (string-prefix-p "✓ Saved" (nth 2 lines)))
      (should (memq 'lispm-ui-menu-item-highlight (ensure-list (get-text-property 2 'face (nth 0 lines)))))
      (should (memq 'lispm-ui-menu-item-disabled (ensure-list (get-text-property 2 'face (nth 3 lines))))))
    (should (= (lispm-ui-menu--item-height) 1))
    (should (equal (cdr (lispm-ui-menu--rows '((:label "a") separator (:label "b")))) 3))))

(ert-deftest lispm-ui-test-choose-without-menus ()
  "Where no menu can be drawn, a pop-up menu's choices are read in the
minibuffer."
  (cl-letf (((symbol-function 'lispm-ui-popup-available-p) #'ignore)
            ((symbol-function 'completing-read) (lambda (&rest _) "Big")))
    (should (equal (lispm-ui-choose-default '((small . "Small") (big . "Big")) 'small) '(big)))))

(defun lispm-ui-test--size (svg)
  "Return the width and height of SVG as a cons."
  (cons (dom-attr svg 'width) (dom-attr svg 'height)))

;;;; lispm-ui-form

(defun lispm-ui-test--form-field (key)
  "Move to the start of the field KEY of the form in this buffer."
  (let ((widget (alist-get key lispm-ui-form--widgets)))
    (goto-char (or (widget-field-start widget) (widget-get widget :from)))))

(defun lispm-ui-test--form-type (key text)
  "Type TEXT into the field KEY of the form in this buffer."
  (lispm-ui-test--form-field key)
  (insert text))

(defun lispm-ui-test--form-press (key &optional nth)
  "Press the NTH (default first) widget of the field KEY, as Return would."
  (let ((widgets (seq-filter (lambda (widget) (eq (widget-get widget :lispm-form-key) key))
                             (lispm-ui-test--form-buttons))))
    (widget-apply-action (nth (or nth 0) widgets))))

(defun lispm-ui-test--form-buttons ()
  "The buttons of the form in this buffer, in order."
  (let (buttons)
    (save-excursion
      (goto-char (point-min))
      (while (not (eobp))
        (when-let* ((widget (widget-at (point))))
          (unless (memq widget buttons) (push widget buttons)))
        (forward-char 1)))
    (nreverse buttons)))

(ert-deftest lispm-ui-test-form ()
  "A form written as data is drawn, filled in, checked and submitted."
  (let* ((submitted nil)
         (glyphs nil)
         (drawn 0)
         (lispm-ui-form-glyph-function (lambda (kind state label) (push (list kind state label) glyphs) nil))
         (lispm-ui-form-drawn-hook (list (lambda () (cl-incf drawn))))
         (buffer (lispm-ui-form
                  "Pet"
                  `((name :type text :label "Name" :required t)
                    (notes :type text-area :label "Notes" :lines 3 :help "Anything.")
                    (kind :type radio :label "Kind" :choices ((cat . "Cat") (dog . "Dog")) :value cat)
                    (barks :type check :text "Barks"
                           :when ,(lambda (values) (eq (alist-get 'kind values) 'dog)))
                    (size :type choice :label "Size" :choices ((small . "Small") (big . "Big")))
                    (age :type text :label "Age"
                         :validate ,(lambda (value) (and value (not (string-match-p "\\`[0-9]+\\'" value))
                                                         "a number"))))
                  :submit "Adopt"
                  :on-submit (lambda (values) (setq submitted values)))))
    (unwind-protect
        (progn
          (with-current-buffer buffer
            (should (eq major-mode 'lispm-ui-form-mode))
            (let ((text (buffer-string)))
              (should (string-prefix-p " Pet\n" text))
              (should (string-match-p "^ Name: " text))
              (should (string-match-p "^ Anything\\.$" text))
              (should (string-match-p "^ Kind: (\\*) Cat\n ( ) Dog$" text))
              (should (string-match-p "Choose… ▾" text))
              (should (string-match-p "\\[Cancel\\] \\[Adopt\\]" text))
              (should-not (string-match-p "Barks" text)))
            ;; Those who dress it are asked for pictures, and told when it is drawn.
            (should (member '(radio on nil) glyphs))
            (should (member '(button default "Adopt") glyphs))
            (should (member '(popup nil "Choose…") glyphs))
            ;; Each control says what it is, to be drawn otherwise, as focused.
            (should (equal (delq nil (mapcar (lambda (widget) (widget-get widget :lispm-form-control))
                                             (lispm-ui-test--form-buttons)))
                           '(radio radio (popup nil "Choose…") (button nil "Cancel") (button default "Adopt"))))
            (should (= drawn 1))
            ;; It starts in its first field.
            (should (eq (lispm-ui-form--key-at (point)) 'name))
            ;; A required field left empty is refused, and point goes there.
            (lispm-ui-test--form-field 'notes)
            (should-error (lispm-ui-form-submit) :type 'user-error)
            (should (eq (lispm-ui-form--key-at (point)) 'name))
            (lispm-ui-test--form-type 'name "Rex")
            (lispm-ui-test--form-type 'notes "Good boy.\nVery good.")
            (should (equal (lispm-ui-form-value 'name) "Rex"))
            (should (equal (lispm-ui-form-value 'notes) "Good boy.\nVery good."))
            ;; Choosing shows the fields that depend on it, keeping what was typed.
            (lispm-ui-test--form-press 'kind 1)
            (should (eq (lispm-ui-form-value 'kind) 'dog))
            (should (string-match-p "( ) Cat\n (\\*) Dog" (buffer-string)))
            (should (string-match-p "\\[ \\] Barks" (buffer-string)))
            (should (equal (lispm-ui-form-value 'name) "Rex"))
            (lispm-ui-test--form-press 'barks)
            (should (eq (lispm-ui-form-value 'barks) t))
            ;; Whatever shows the form shows a pop-up menu's choices.
            (let* ((asked nil)
                   (lispm-ui-form-choose-function
                    (lambda (label choices value _event) (setq asked (list label choices value)) '(big))))
              (lispm-ui-test--form-press 'size)
              (should (equal asked '("Size" ((small . "Small") (big . "Big")) nil))))
            (should (eq (lispm-ui-form-value 'size) 'big))
            (should (string-match-p "Big ▾" (buffer-string)))
            ;; Drawn again, as when the look changes, it keeps its values.
            (lispm-ui-form-redraw)
            (should (= drawn 5))
            (should (equal (lispm-ui-form-value 'name) "Rex"))
            (should (string-match-p "Big ▾" (buffer-string)))
            ;; A value its check refuses is refused.
            (lispm-ui-test--form-type 'age "two")
            (should (equal (cadr (should-error (lispm-ui-form-submit) :type 'user-error)) "Age: a number"))
            (lispm-ui-test--form-field 'age)
            (delete-region (point) (+ (point) 3))
            (insert "2")
            (lispm-ui-form-submit))
          (should (equal submitted '((name . "Rex") (notes . "Good boy.\nVery good.") (kind . dog)
                                     (barks . t) (size . big) (age . "2"))))
          (should-not (buffer-live-p buffer)))
      (when (buffer-live-p buffer) (kill-buffer buffer)))))

(ert-deftest lispm-ui-test-form-buttons ()
  "A row of push buttons does what each says, in the form's buffer, and a
help that is a function says how things stand each time the form is drawn."
  (let* ((pressed nil)
         (stands "Not asked")
         (glyphs nil)
         (submitted nil)
         (lispm-ui-form-glyph-function (lambda (kind state label) (push (list kind state label) glyphs) nil))
         (buffer (lispm-ui-form
                  "Server"
                  `((address :type text :label "Address" :value "http://a:1"
                             :help ,(lambda (values) (format "%s: %s" (alist-get 'address values) stands)))
                    (actions :type buttons
                             :buttons (("Test" . ,(lambda () (push (cons 'test (lispm-ui-form-value 'address)) pressed)))
                                       ("Open" . ,(lambda () (push 'open pressed))))))
                  :on-submit (lambda (values) (setq submitted values)))))
    (unwind-protect
        (progn
          (should (memq 'buttons lispm-ui-form-types))
          (with-current-buffer buffer
            (let ((text (buffer-string)))
              (should (string-match-p "\\[Test\\] \\[Open\\]" text))
              (should (string-match-p "http://a:1: Not asked" text)))
            (should (member '(button nil "Test") glyphs))
            (should (member '(button nil "Open") glyphs))
            ;; Each button is the field's, as the keyboard and a focus ring find it.
            (lispm-ui-test--form-press 'actions 0)
            (lispm-ui-test--form-press 'actions 1)
            (should (equal pressed '(open (test . "http://a:1"))))
            ;; Drawn again, its help says how things stand now.
            (setq stands "Answers")
            (lispm-ui-form-redraw)
            (should (string-match-p "http://a:1: Answers" (buffer-string)))
            (should-not (string-match-p "Not asked" (buffer-string)))
            (lispm-ui-form-submit))
          ;; Buttons have no value of their own.
          (should (equal submitted '((address . "http://a:1")))))
      (when (buffer-live-p buffer) (kill-buffer buffer)))))

(ert-deftest lispm-ui-test-form-layout ()
  "A form is laid out as a dialog: its labels end in one column, its
controls start in the next, its fields reach one right edge; a heading's
fields are framed in a group box whose edges whatever shows the form
gives, a text area is a panel with a side on each of its lines, and the
title goes where the window shows it instead."
  (let* ((parts nil)
         (lispm-ui-form-group-function
          (lambda (part &rest args)
            (push (cons part args) parts)
            (pcase part ('top (format "[%s]" (cadr args))) ('bottom "[end]") ('side "|"))))
         (buffer (with-temp-buffer
                   (lispm-ui-form "Pet" '((who :type heading :label "Pet")
                                       (name :type text :label "Name")
                                       (notes :type text-area :label "Notes" :lines 2)
                                       (kind :type choice :label "Kind" :choices ((cat . "Cat"))))))))
    (unwind-protect
        (with-current-buffer buffer
          (let ((geometry lispm-ui-form--geometry)
                (text (buffer-substring-no-properties (point-min) (point-max))))
            (should (< (plist-get geometry :left) (plist-get geometry :label)
                       (plist-get geometry :control) (plist-get geometry :right)
                       (plist-get geometry :outer)))
            (should (= (plist-get geometry :right)
                       (+ (plist-get geometry :control) (* lispm-ui-form-width (plist-get geometry :em)))))
            ;; The group box, its sides on the rows of its fields.
            (should (string-match-p "^ \\[Pet\\]$" text))
            (should (string-match-p "^ | Name:  .*|$" text))
            (should (string-match-p "^ \\[end\\]$" text))
            (should (assq 'top parts))
            ;; Each label ends where the column does, as its space says.
            (goto-char (point-min))
            (search-forward "Name:")
            (let ((space (get-text-property (- (point) 6) 'display)))
              (should (equal (car space) 'space))
              (should (= (+ (car (plist-get (cdr space) :align-to)) (lispm-ui-form--measure (lispm-ui-form--label-text "Name")))
                         (plist-get geometry :label))))
            ;; A text field reaches the right edge, its padding one blank.
            (let ((field (alist-get 'name lispm-ui-form--widgets)))
              (should (equal (get-text-property (1- (widget-field-end field)) 'display)
                             `(space :align-to (,(plist-get geometry :right)))))
              (should (eq (get-text-property (widget-field-text-end field) 'invisible) t))
              (lispm-ui-test--form-type 'name "Rex")
              (should (equal (get-text-property (1- (widget-field-end field)) 'display)
                             `(space :align-to (,(plist-get geometry :right)))))
              (should-not (get-text-property (- (widget-field-text-end field) 1) 'display))
              (should-not (get-text-property (- (widget-field-text-end field) 1) 'invisible))
              (should (equal (lispm-ui-form-value 'name) "Rex")))
            ;; A text area: its later lines lined up, a side at each line's end.
            (let* ((area (alist-get 'notes lispm-ui-form--widgets))
                   (pads (widget-get area :lispm-form-pads)))
              (should (= (length pads) 2))
              (should (string-match-p "|\\'" (overlay-get (car pads) 'before-string)))
              (should (string-prefix-p " |" (overlay-get (widget-get area :field-overlay) 'line-prefix)))
              ;; Each of its lines starts at its side, the last one too.
              (save-excursion
                (goto-char (overlay-start (widget-get area :field-overlay)))
                (dotimes (_ 2)
                  (should (get-char-property (point) 'line-prefix))
                  (forward-line 1)))
              ;; Typed in, it is shaped again.
              (lispm-ui-test--form-type 'notes "a\nb")
              (should (= (length (widget-get area :lispm-form-pads)) 3)))
            ;; A check box's long text widens it, half as wide again at most.
            (dolist (case `((10 . 0) (,(+ lispm-ui-form-width 4) . 8) (,(* 2 lispm-ui-form-width) . 17)))
              (let ((buffer (lispm-ui-form "Pet" `((long :type check :text ,(make-string (car case) ?x))))))
                (unwind-protect
                    (with-current-buffer buffer
                      (should (= (plist-get lispm-ui-form--geometry :right)
                                 (+ (plist-get lispm-ui-form--geometry :control) lispm-ui-form-width
                                    (min (cdr case) (/ lispm-ui-form-width 2))))))
                  (kill-buffer buffer))))
            ;; Shown where its window is titled with it, it shows no title.
            (setq lispm-ui-form-show-header nil)
            (lispm-ui-form-redraw)
            (should-not (string-match-p "^ Pet\n" (buffer-string)))
            (should-not (string-match-p "TAB goes" (buffer-string)))))
      (kill-buffer buffer))))

;; Keys go through the command loop, which moves point after each
;; command out of what is displayed otherwise, as a field's padding.
(ert-deftest lispm-ui-test-form-typing ()
  "What is typed into a form, key by key, goes where point is: a text
field keeps what is typed together, its blanks too, and point does not
wander into its padding; a text area takes its lines."
  (let ((buffer (lispm-ui-form "Pet" '((name :type text :label "Name")
                                    (motto :type text :label "Motto")
                                    (notes :type text-area :label "Notes" :lines 2)))))
    (unwind-protect
        (save-window-excursion
          (switch-to-buffer buffer)
          (execute-kbd-macro (kbd "R e x TAB G o o d SPC d o g C-f C-f ! TAB"))
          (execute-kbd-macro (kbd "S i t s . RET S t a y s ."))
          (should (equal (lispm-ui-form-value 'name) "Rex"))
          (should (equal (lispm-ui-form-value 'motto) "Good dog!"))
          (should (equal (lispm-ui-form-value 'notes) "Sits.\nStays."))
          ;; Typed into a text area, its text takes no face of its frame.
          (let ((area (widget-get (alist-get 'notes lispm-ui-form--widgets) :field-overlay)))
            (should-not (text-property-not-all (overlay-start area) (overlay-end area) 'face nil)))
          ;; What is shown of a field ends where its text does.
          (let ((field (alist-get 'motto lispm-ui-form--widgets)))
            (should (eq (get-text-property (widget-field-text-end field) 'invisible) t))
            (should-not (get-text-property (1- (widget-field-text-end field)) 'invisible))))
      (kill-buffer buffer))))

(defun lispm-ui-test--form-shown (key)
  "What the text field KEY of the form in this buffer shows of its text."
  (let ((field (alist-get key lispm-ui-form--widgets))
        (shown ""))
    (dotimes (i (- (widget-field-text-end field) (widget-field-start field)))
      (let ((position (+ (widget-field-start field) i)))
        (unless (get-text-property position 'invisible)
          (setq shown (concat shown (string (char-after position)))))))
    shown))

(ert-deftest lispm-ui-test-form-long-text ()
  "A text field is as wide as the form's fields, whatever is pasted into it:
it keeps to one line, shows what its width holds, scrolled to show
point while point is in it, and its start once point has left it."
  (let ((buffer (lispm-ui-form "Pet" '((name :type text :label "Name")
                                    (motto :type text :label "Motto"))))
        (text "abcdefghij0123456789ABCDEFGHIJ0123456789klmnopqrst")
        (room (1- lispm-ui-form-width)))
    (unwind-protect
        (save-window-excursion
          (switch-to-buffer buffer)
          (lispm-ui-test--form-field 'name)
          (kill-new (concat text "\n"))
          (execute-kbd-macro (kbd "C-y"))
          ;; The line break pasted is taken out: the field stays one line.
          (should (equal (lispm-ui-form-value 'name) text))
          (let ((field (alist-get 'name lispm-ui-form--widgets)))
            (should-not (string-match-p "\n" (buffer-substring (widget-field-start field)
                                                               (widget-field-end field))))
            ;; Its end is shown, as much as fits, point after it.
            (should (= (point) (widget-field-text-end field)))
            (should (equal (lispm-ui-test--form-shown 'name) (substring text (- room))))
            ;; Back at its start, its start is shown.
            (execute-kbd-macro (kbd "C-a"))
            (should (= (point) (widget-field-start field)))
            (should (equal (lispm-ui-test--form-shown 'name) (substring text 0 room)))
            ;; Moved past what is shown, it scrolls by as much.
            (execute-kbd-macro (make-vector (1+ room) ?\C-f))
            (should (equal (lispm-ui-test--form-shown 'name) (substring text 1 (1+ room))))
            ;; Drawn again, it still shows point.
            (lispm-ui-form-redraw)
            (should (equal (lispm-ui-test--form-shown 'name) (substring text 1 (1+ room)))))
          ;; Left, it shows its start.
          (execute-kbd-macro (kbd "TAB"))
          (should (equal (lispm-ui-test--form-shown 'name) (substring text 0 room)))
          ;; Back at its end, text taken away brings back what was
          ;; scrolled out.
          (lispm-ui-test--form-field 'name)
          (execute-kbd-macro (kbd "C-e"))
          (should (equal (lispm-ui-test--form-shown 'name) (substring text (- room))))
          (execute-kbd-macro (make-vector 30 ?\d))
          (should (equal (lispm-ui-form-value 'name) (substring text 0 20)))
          (should (equal (lispm-ui-test--form-shown 'name) (substring text 0 20))))
      (kill-buffer buffer))))

(ert-deftest lispm-ui-test-form-accessors ()
  "What a form shows is read by its accessors, from its buffer or another."
  (let ((buffer (lispm-ui-form "Pet" '((name :type text :label "Name")))))
    (unwind-protect
        (progn
          (should (equal (lispm-ui-form-title buffer) "Pet"))
          (should (assq 'name (lispm-ui-form-widgets buffer)))
          (should (plist-get (lispm-ui-form-geometry buffer) :right))
          (with-current-buffer buffer
            (should (equal (lispm-ui-form-title) "Pet"))))
      (kill-buffer buffer))))

(defun lispm-ui-test--form-text (key)
  "The text the field KEY of the form in this buffer holds, as it is shown."
  (let ((field (alist-get key lispm-ui-form--widgets)))
    (buffer-substring-no-properties (widget-field-start field) (widget-field-text-end field))))

(ert-deftest lispm-ui-test-form-password ()
  "A password is typed into a field showing stars, never its text, drawn
again too; its value is what was typed, a star or a blank in it kept,
the line break of a paste taken out."
  (let* ((submitted nil)
         (buffer (lispm-ui-form "Account" '((user :type text :label "User")
                                            (password :type password :label "Password"))
                                :values '((password . "old"))
                                :on-submit (lambda (values) (setq submitted values)))))
    (unwind-protect
        (with-current-buffer buffer
          (should (memq 'password lispm-ui-form-types))
          (should (equal (lispm-ui-test--form-text 'password) "***"))
          ;; As wide as a text field, its padding one blank.
          (let ((field (alist-get 'password lispm-ui-form--widgets)))
            (should (equal (get-text-property (1- (widget-field-end field)) 'display)
                           `(space :align-to (,(plist-get lispm-ui-form--geometry :right))))))
          (should (string-match-p "Password: \\*\\*\\*" (buffer-string)))
          (should (equal (lispm-ui-form-value 'password) "old"))
          (let ((field (alist-get 'password lispm-ui-form--widgets)))
            (delete-region (widget-field-start field) (widget-field-text-end field)))
          (lispm-ui-test--form-type 'password " a*b\nc")
          (should (equal (lispm-ui-form-value 'password) " a*bc"))
          (should (equal (lispm-ui-test--form-text 'password) "*****"))
          (lispm-ui-form-redraw)
          (should (equal (lispm-ui-test--form-text 'password) "*****"))
          (should (equal (widget-value (alist-get 'password lispm-ui-form--widgets)) " a*bc"))
          (lispm-ui-test--form-type 'user "me")
          (lispm-ui-form-submit)
          (should (equal submitted '((user . "me") (password . " a*bc")))))
      (when (buffer-live-p buffer) (kill-buffer buffer)))))

(ert-deftest lispm-ui-test-form-password-characters ()
  "A password keeps any character typed or pasted, its buffer holding stars."
  (let ((buffer (lispm-ui-form "Account" '((password :type password :label "Password"))
                               :values '((password . "ä中* "))))
        (kill-ring nil)
        (kill-ring-yank-pointer nil)
        (text "pä中* "))
    (unwind-protect
        (save-window-excursion
          (switch-to-buffer buffer)
          (should (equal (lispm-ui-test--form-text 'password) "****"))
          (let ((field (alist-get 'password lispm-ui-form--widgets)))
            (should (equal (widget-value field) "ä中* "))
            (delete-region (widget-field-start field) (widget-field-text-end field))
            (execute-kbd-macro (vconcat text))
            (should (equal (lispm-ui-form-value 'password) text))
            (should (equal (widget-value field) text))
            (should (equal (lispm-ui-test--form-text 'password) "*****"))
            ;; A paste in the middle keeps its spaces and loses its line breaks.
            (execute-kbd-macro (kbd "C-a C-f"))
            (kill-new "é\n中\r* ")
            (execute-kbd-macro (kbd "C-y"))
            (setq text "pé中* ä中* ")
            (should (equal (lispm-ui-form-value 'password) text))
            (should (equal (widget-value field) text))
            (should (equal (lispm-ui-test--form-text 'password) (make-string (length text) ?*)))
            ;; More than its padded size still scrolls to show point.
            (execute-kbd-macro (kbd "C-e"))
            (kill-new (concat (make-string 210 ?中) " \n"))
            (execute-kbd-macro (kbd "C-y"))
            (setq text (concat text (make-string 210 ?中) " "))
            (should (equal (lispm-ui-form-value 'password) text))
            (should (equal (widget-value field) text))
            (should (equal (lispm-ui-test--form-text 'password) (make-string (length text) ?*)))
            (should (= (point) (widget-field-text-end field)))
            (should (equal (lispm-ui-test--form-shown 'password) (make-string (1- lispm-ui-form-width) ?*)))
            (lispm-ui-form-redraw)
            (setq field (alist-get 'password lispm-ui-form--widgets))
            (should (equal (widget-value field) text))
            (should (equal (lispm-ui-test--form-text 'password) (make-string (length text) ?*)))
            ;; Copying and killing the field gives only its stars.
            (copy-region-as-kill (widget-field-start field) (widget-field-text-end field))
            (should (equal (current-kill 0) (make-string (length text) ?*)))
            (kill-region (widget-field-start field) (widget-field-text-end field))
            (should (equal (current-kill 0) (make-string (length text) ?*)))
            (should (equal (widget-value field) ""))
            (should-not (lispm-ui-form-value 'password))))
      (kill-buffer buffer))))

(ert-deftest lispm-ui-test-form-on-change ()
  "A field's :on-change is called with its value each time it is changed,
and may change the others: the form is drawn again once a text's change
is done, at once after a choice; `lispm-ui-form-set' from elsewhere draws
it again at once."
  (let* ((changes nil)
         (drawn 0)
         (lispm-ui-form-drawn-hook (list (lambda () (cl-incf drawn))))
         (buffer (lispm-ui-form
                  "Server"
                  `((address :type text :label "Address"
                             :on-change ,(lambda (value)
                                           (push (cons 'address value) changes)
                                           (when (equal value "a@b")
                                             (lispm-ui-form-set 'host "mail.b"))))
                    (host :type text :label "Server")
                    (security :type choice :label "Security"
                              :choices ((tls . "SSL/TLS") (none . "None")) :value tls
                              :on-change ,(lambda (value)
                                            (push (cons 'security value) changes)
                                            (lispm-ui-form-set 'port (if (eq value 'tls) "993" "143"))))
                    (port :type text :label "Port" :value "993")
                    (keep :type check :text "Keep"
                          :on-change ,(lambda (value) (push (cons 'keep value) changes)))))))
    (unwind-protect
        (with-current-buffer buffer
          (should (= drawn 1))
          (lispm-ui-test--form-type 'address "a@")
          (should (equal changes '((address . "a@"))))
          (lispm-ui-test--form-type 'address "b")
          (should (equal (car changes) '(address . "ba@")))
          (let ((field (alist-get 'address lispm-ui-form--widgets)))
            (delete-region (widget-field-start field) (widget-field-text-end field)))
          (lispm-ui-test--form-type 'address "a@b")
          (should (equal (car changes) '(address . "a@b")))
          ;; Not drawn while the text is being changed: once it is done.
          (should (= drawn 1))
          (should lispm-ui-form--stale)
          (should (equal (lispm-ui-form-value 'host) "mail.b"))
          (should (lispm-ui-test--wait (lambda () (not lispm-ui-form--stale))))
          (should (= drawn 2))
          (should (equal (widget-value (alist-get 'host lispm-ui-form--widgets)) "mail.b"))
          (should (equal (lispm-ui-form-value 'address) "a@b"))
          ;; A choice is drawn again once, with what its :on-change set.
          (let ((lispm-ui-form-choose-function (lambda (&rest _) '(none))))
            (lispm-ui-test--form-press 'security))
          (should (equal (car changes) '(security . none)))
          (should (= drawn 3))
          (should (equal (widget-value (alist-get 'port lispm-ui-form--widgets)) "143"))
          (should-not lispm-ui-form--stale)
          (lispm-ui-test--form-press 'keep)
          (should (equal (car changes) '(keep . t)))
          ;; From elsewhere, as a reply come back, it is drawn again at
          ;; once, once for all it sets.
          (lispm-ui-form-set 'host "imap.b" 'port "995")
          (should (= drawn 5))
          (should (equal (widget-value (alist-get 'host lispm-ui-form--widgets)) "imap.b"))
          (should (equal (widget-value (alist-get 'port lispm-ui-form--widgets)) "995")))
      (kill-buffer buffer))
    (with-temp-buffer
      (should-error (lispm-ui-form-set 'host "x") :type 'user-error))))

(ert-deftest lispm-ui-test-form-keys-in-fields ()
  "The form's keys work in its text fields and text areas too, as C-c C-c
and those of a mode of its own, while what is typed there goes in."
  (let ((buffer (lispm-ui-form "Pet" '((name :type text :label "Name")
                                       (secret :type password :label "Secret")
                                       (notes :type text-area :label "Notes" :lines 2)
                                       (kind :type choice :label "Kind" :choices ((cat . "Cat")))))))
    (unwind-protect
        (save-window-excursion
          (switch-to-buffer buffer)
          (dolist (key '(name secret notes kind))
            (lispm-ui-test--form-field key)
            (should (eq (key-binding (kbd "C-c C-c")) #'lispm-ui-form-submit))
            (should (eq (key-binding (kbd "C-c C-k")) #'lispm-ui-form-cancel))
            (should (eq (key-binding (kbd "TAB")) #'widget-forward)))
          (lispm-ui-test--form-field 'name)
          (should (eq (key-binding (kbd "C-k")) #'widget-kill-line))
          (should (eq (key-binding "a") #'self-insert-command))
          ;; The last line of a text area too.
          (let ((area (alist-get 'notes lispm-ui-form--widgets)))
            (goto-char (1- (widget-field-end area)))
            (should (eq (key-binding (kbd "C-c C-c")) #'lispm-ui-form-submit))))
      (kill-buffer buffer))))

(defun lispm-ui-test--form-mouse (type position &optional end)
  "Run the mouse command of TYPE at POSITION, dragged to END when given."
  (let* ((position (if (markerp position) (marker-position position) position))
         (start (list (selected-window) position '(0 . 0) 0 nil position))
         (finish (and end (list (selected-window) end '(10 . 0) 0 nil end)))
         (count (cond ((memq 'triple (event-modifiers type)) 3)
                      ((memq 'double (event-modifiers type)) 2)))
         (event (append (list type start) (when (or finish count) (list (or finish count)))))
         (last-input-event event)
         (unread-command-events (list (list 'mouse-1 start)))
         (command (key-binding (vector type) nil nil position)))
    (should (commandp command))
    (call-interactively command nil (vector event))
    (run-hooks 'post-command-hook)))

(ert-deftest lispm-ui-test-form-mouse-selection ()
  "A repeated click selects a whole one-line value, without its padding;
a text area still selects words, and a drag still selects text."
  (let* ((lispm-ui-current-palette nil)
         (transient-mark-mode nil)
         (buffer (lispm-ui-form "Pet" '((name :type text :label "Name" :value "Good dog")
                                         (secret :type password :label "Secret" :value "a b*c")
                                         (notes :type text-area :label "Notes" :value "Good dog.")))))
    (unwind-protect
        (save-window-excursion
          (switch-to-buffer buffer)
          (dolist (key '(name secret))
            (let* ((field (alist-get key lispm-ui-form--widgets))
                   (start (widget-field-start field))
                   (end (+ start (length (widget-value field)))))
              (dolist (type '(double-down-mouse-1 double-mouse-1
                             triple-down-mouse-1 triple-mouse-1))
                (deactivate-mark)
                (lispm-ui-test--form-mouse type (1+ start))
                (should (region-active-p))
                (should (= (region-beginning) start))
                (should (= (region-end) end))
                (should (= (point) end))
                (should (get-text-property end 'lispm-ui-form-padding)))))
          (let ((start (widget-field-start (alist-get 'notes lispm-ui-form--widgets))))
            (lispm-ui-test--form-mouse 'double-mouse-1 (1+ start))
            (should (= (region-beginning) start))
            (should (= (region-end) (+ start 4))))
          (let ((start (widget-field-start (alist-get 'name lispm-ui-form--widgets))))
            (lispm-ui-test--form-mouse 'mouse-1 (1+ start))
            (should (= (point) (1+ start)))
            (lispm-ui-test--form-mouse 'drag-mouse-1 (1+ start) (+ start 6))
            (should (= (region-beginning) (1+ start)))
            (should (= (region-end) (+ start 6)))))
      (kill-buffer buffer))))

(ert-deftest lispm-ui-test-form-mouse-keeps-point ()
  "A click on a control that draws the form again leaves point in the
field it was in, where it was; pointer movement or frame focus events
during the press do not abort the first click."
  (let* ((lispm-ui-current-palette (apply #'lispm-ui-derive-palette lispm-ui-test--classic))
         (clicked 0)
         (buffer (cl-letf (((symbol-function 'widget-image-find)
                            (lambda (image) (and (eq (car-safe image) 'image) image))))
                   (lispm-ui-form "Pet" `((name :type text :label "Name" :value "Rex")
                                          (check :type check :label "Check")
                                          (act :type buttons
                                               :buttons (("Choose…" . ,(lambda () (cl-incf clicked))))))))))
    (unwind-protect
        (save-window-excursion
          (switch-to-buffer buffer)
          (let ((here (+ 2 (widget-field-start (alist-get 'name lispm-ui-form--widgets))))
                (box (alist-get 'check lispm-ui-form--widgets))
                (btn (alist-get 'act lispm-ui-form--widgets)))
            (goto-char here)
            (lispm-ui-test--form-mouse 'down-mouse-1 (widget-get box :from))
            (should (lispm-ui-form-value 'check))
            (should (= (point) here))
            (should (eq (lispm-ui-form--key-at (point)) 'name))
            ;; Even when `switch-frame' and `mouse-movement' arrive before
            ;; `mouse-1', the button activates on the first click.
            (let* ((btn (alist-get 'act lispm-ui-form--widgets))
                   (pos (overlay-start (widget-get btn :button-overlay)))
                   (start (list (selected-window) pos '(0 . 0) 0 nil pos))
                   (moved (list (selected-window) pos '(2 . 1) 0 nil pos))
                   (event (list 'down-mouse-1 start))
                   (last-input-event event)
                   (unread-command-events
                    (list (list 'switch-frame (selected-frame))
                          (list 'mouse-movement moved)
                          (list 'drag-mouse-1 start moved))))
              (lispm-ui-form--mouse event)
              (should (= clicked 1))
              (should (= (point) here)))))
      (kill-buffer buffer))))

(ert-deftest lispm-ui-test-form-mouse-empty ()
  "Clicks and drags on titles, labels, help and empty space leave point
and the region where they were."
  (let* ((lispm-ui-current-palette nil)
         (buffer (lispm-ui-form "Pet" '((name :type text :label "Name" :value "Rex"
                                               :help "Anything.")))))
    (unwind-protect
        (save-window-excursion
          (switch-to-buffer buffer)
          (let ((here (point))
                (positions (cons (point-min)
                                 (mapcar (lambda (text)
                                           (save-excursion
                                             (goto-char (point-min))
                                             (search-forward text)
                                             (1- (point))))
                                         '("Pet" "Name:" "Anything.")))))
            (dolist (position positions)
              (dolist (type '(down-mouse-1 mouse-1 drag-mouse-1
                             double-down-mouse-1 double-mouse-1
                             triple-down-mouse-1 triple-mouse-1))
                (push-mark (1+ here) t t)
                (lispm-ui-test--form-mouse type position
                                          (and (eq type 'drag-mouse-1) here))
                (should (= (point) here))
                (should (= (mark) (1+ here)))
                (should mark-active)))))
      (kill-buffer buffer))))

(ert-deftest lispm-ui-test-form-mouse-cursor ()
  "Buttons work with the mouse, with a cursor only in a dressed form's
text fields; a form without a palette or on a terminal keeps its cursor."
  (dolist (style '(dressed plain terminal))
    (let ((lispm-ui-current-palette
           (unless (eq style 'plain)
             (apply #'lispm-ui-derive-palette lispm-ui-test--classic)))
          (widget-button-click-moves-point t)
          (lispm-ui-form-choose-function (lambda (&rest _) '(big)))
          (pressed nil))
      (cl-letf (((symbol-function 'lispm-ui-tty-p)
                 (lambda (&optional _) (eq style 'terminal)))
                ((symbol-function 'widget-image-find)
                 (lambda (image) (and (eq (car-safe image) 'image) image))))
        (let ((buffer (lispm-ui-form
                       "Pet" `((name :type text :label "Name" :value "Rex")
                               (secret :type password :label "Secret" :value "abc")
                               (notes :type text-area :label "Notes" :value "Sits.")
                               (actions :type buttons :buttons (("Test" . ,(lambda () (setq pressed t)))))
                               (check :type check :label "Check")
                               (kind :type radio :label "Kind" :value dog
                                     :choices ((cat . "Cat") (dog . "Dog")))
                               (size :type choice :label "Size" :choices ((small . "Small") (big . "Big")))))))
          (unwind-protect
              (save-window-excursion
                (switch-to-buffer buffer)
                (dolist (key '(actions check kind size))
                  (let* ((button (seq-find (lambda (widget)
                                            (eq (widget-get widget :lispm-form-key) key))
                                          (lispm-ui-test--form-buttons)))
                         (position (overlay-start (widget-get button :button-overlay))))
                    (lispm-ui-test--form-mouse 'down-mouse-1 position)
                    (should (widget-at (point)))
                    (if (eq style 'dressed)
                        (should-not cursor-type)
                      (should cursor-type))))
                (should pressed)
                (should (lispm-ui-form-value 'check))
                (should (eq (lispm-ui-form-value 'kind) 'cat))
                (should (eq (lispm-ui-form-value 'size) 'big))
                (dolist (key '(name secret notes))
                  (lispm-ui-test--form-mouse
                   'mouse-1 (widget-field-start (alist-get key lispm-ui-form--widgets)))
                  (should cursor-type)
                  (should (equal cursor-type (default-value 'cursor-type)))))
            (kill-buffer buffer)))))))

(ert-deftest lispm-ui-test-form-no-line-highlight ()
  "A form opts out of global line highlighting; dressing a foreign form
also turns off its local line highlighting."
  (let* ((global-hl-line-mode t)
         (buffer (lispm-ui-form "Pet" '((name :type text :label "Name")))))
    (unwind-protect
        (with-current-buffer buffer
          (should (local-variable-p 'global-hl-line-mode))
          (should-not global-hl-line-mode)
          (global-hl-line-highlight)
          (should-not global-hl-line-overlay))
      (kill-buffer buffer)))
  (let ((lispm-ui-current-palette (apply #'lispm-ui-derive-palette lispm-ui-test--classic)))
    (with-temp-buffer
      (insert "Settings\n")
      (hl-line-mode 1)
      (setq-local global-hl-line-mode t)
      (lispm-ui-form-dress)
      (should (local-variable-p 'global-hl-line-mode))
      (should-not global-hl-line-mode)
      (should-not hl-line-mode)
      (should-not hl-line-overlay))))

(defvar-local lispm-ui-test--settings-note nil
  "What the settings of `lispm-ui-test-form-instant' say, set before they are drawn.")

(define-derived-mode lispm-ui-test-settings-mode lispm-ui-form-mode "Settings"
  "Settings, a form of a mode of its own, for `lispm-ui-test-form-instant'.")

(ert-deftest lispm-ui-test-form-instant ()
  "A form applying its changes at once has no Cancel button, and a button
closing it only when it names one; C-c C-c and C-c C-k close it.  It
may be put in a mode of its own, derived from the form's, and set up in
its buffer before it is drawn."
  (let* ((closed nil)
         (fields `((wrap :type check :text "Wrap lines"
                         :help ,(lambda (_) lispm-ui-test--settings-note))))
         (make (lambda (&rest more)
                 (apply #'lispm-ui-form "Settings" fields :instant t
                        :mode #'lispm-ui-test-settings-mode
                        :setup (lambda () (setq lispm-ui-test--settings-note "Long lines wrap."))
                        :on-submit (lambda (_) (push 'submit closed))
                        :on-cancel (lambda () (push 'cancel closed))
                        more))))
    (let ((buffer (funcall make)))
      (with-current-buffer buffer
        (should (eq major-mode 'lispm-ui-test-settings-mode))
        (should (string-match-p "Long lines wrap\\." (buffer-string)))
        (should (string-match-p "changes take effect at once · C-c C-c closes" (buffer-string)))
        (should-not (string-match-p "Cancel\\|OK" (buffer-string)))
        (should-not (seq-filter (lambda (widget) (eq (car-safe (widget-get widget :lispm-form-control)) 'button))
                                (lispm-ui-test--form-buttons)))
        (lispm-ui-form-cancel))
      (should-not (buffer-live-p buffer)))
    (let ((buffer (funcall make :submit "Done")))
      (with-current-buffer buffer
        (should (equal (delq nil (mapcar (lambda (widget) (widget-get widget :lispm-form-control))
                                         (lispm-ui-test--form-buttons)))
                       '(check (button default "Done"))))
        (lispm-ui-form-submit))
      (should-not (buffer-live-p buffer)))
    (should (equal closed '(submit cancel))))
  (should-error (lispm-ui-form "Settings" nil :mode #'fundamental-mode)))

(ert-deftest lispm-ui-test-form-rows ()
  "A list of things is drawn a row each: its columns lined up, the last
cut to the room its buttons leave, which stand at the right and do what
each says; a help under a row; what the field says when there are none.
It is asked again each time the form is drawn, and has no value."
  (let* ((pressed nil)
         (rows (list (list :text (list "Home" "me@home.example")
                           :buttons `(("Edit…" . ,(lambda () (push 'edit-home pressed)))
                                      ("Remove" . ,(lambda () (push 'remove-home pressed)))))
                     (list :text (list "Work account" (concat "me@work.example · default " (make-string 80 ?x)))
                           :help (propertize "Not answering" 'face 'error)
                           :buttons `(("Edit…" . ,(lambda () (push 'edit-work pressed)))
                                      ("Remove" . ,(lambda () (push 'remove-work pressed)))))))
         (submitted nil)
         (lispm-ui-form-width 60)
         (buffer (lispm-ui-form "Accounts"
                                `((accounts :type rows :rows ,(lambda (_values) rows) :empty "No account yet")
                                  (name :type text :label "Name")
                                  (more :type rows :label "More" :rows ((:text "Only one")))
                                  (sign-in :type rows :label "Sign in"
                                           :rows ((:buttons (("Sign In…" . ignore))) (:text "Signed in"))))
                                :on-submit (lambda (values) (setq submitted values)))))
    (unwind-protect
        (with-current-buffer buffer
          (should (memq 'rows lispm-ui-form-types))
          (let ((text (buffer-string))
                (geometry lispm-ui-form--geometry))
            (should (string-match-p "Home +me@home\\.example +\\[Edit…\\] \\[Remove\\]$" text))
            (should (string-match-p "Work account +me@work\\.example · default x+… +\\[Edit…\\] \\[Remove\\]$" text))
            ;; The help is in its own face beneath the help's.
            (goto-char (point-min))
            (search-forward "Not answering")
            (should (equal (get-text-property (1- (point)) 'face) '(error lispm-ui-form-help)))
            ;; Without a label, a list starts where the labels do; with
            ;; one, where the controls do; its columns are lined up.
            (cl-flet ((at (text)
                        (goto-char (point-min))
                        (search-forward text)
                        (plist-get (cdr (get-text-property (- (point) (length text) 1) 'display))
                                   :align-to)))
              (should (equal (at "Home") (list (plist-get geometry :start))))
              (should (equal (at "Work account") (list (plist-get geometry :start))))
              (should (equal (at "me@home") (at "me@work")))
              (should (equal (at "Only one") (list (plist-get geometry :control))))
              ;; A row of buttons alone has them where its text would be.
              (should (equal (at "[Sign In…]") (list (plist-get geometry :control))))
              (should (equal (at "Signed in") (list (plist-get geometry :control)))))
            ;; The form widened to hold its rows, half as wide again at most.
            (should (= (plist-get geometry :right)
                       (+ (plist-get geometry :control) (/ (* 3 60 (plist-get geometry :em)) 2))))
            ;; What is cut fits before the buttons.
            (goto-char (point-min))
            (search-forward "x…")
            (should (<= (lispm-ui-form--measure (buffer-substring (line-beginning-position) (point)))
                        (- (plist-get geometry :right)
                           (lispm-ui-form--buttons-width (plist-get (cadr rows) :buttons))
                           (plist-get geometry :em)))))
          ;; It starts at its first button, each a button of the field.
          (lispm-ui-form--first-field)
          (should (eq (lispm-ui-form--key-at (point)) 'accounts))
          (dotimes (n 4) (lispm-ui-test--form-press 'accounts n))
          (should (equal pressed '(remove-work edit-work remove-home edit-home)))
          ;; Asked again when drawn: none left, it says so.
          (setq rows nil)
          (lispm-ui-form-redraw)
          (should (string-match-p "^ No account yet$" (buffer-string)))
          (lispm-ui-form-submit)
          (should (equal submitted '((name)))))
      (when (buffer-live-p buffer) (kill-buffer buffer)))))

(ert-deftest lispm-ui-test-form-status ()
  "A status is said again where it stands, of one line or several, the
rest of the form left as it is: what is being typed, where point is,
its buttons, another status after it; those who dress it are told.
Not shown, it is kept for when it is."
  (let* ((drawn 0)
         (tested 0)
         (lispm-ui-form-drawn-hook (list (lambda () (cl-incf drawn))))
         (lispm-ui-form-group-function
          (lambda (part &rest args) (pcase part ('top (format "[%s]" (cadr args))) ('bottom "[end]") ('side "|"))))
         (buffer (lispm-ui-form
                  "Server"
                  `((address :type text :label "Address")
                    (connection :type heading :label "Connection")
                    (status :type status :label "Status" :value "Not tested yet." :help "Both\nservers.")
                    (also :type status :label "Also" :value "One")
                    (hidden :type status :label "Hidden" :when ,(lambda (_) nil))
                    (test :type buttons :buttons (("Test" . ,(lambda () (cl-incf tested)))))))))
    (unwind-protect
        (with-current-buffer buffer
          (should (memq 'status lispm-ui-form-types))
          (should (string-match-p "^ | Status: Not tested yet\\. *|\n | *Both *|\n | *servers\\. *|\n | Also: One *|$"
                                  (buffer-string)))
          (lispm-ui-test--form-type 'address "imap.exam")
          (let ((field (alist-get 'address lispm-ui-form--widgets))
                (here (point)))
            (lispm-ui-form-set 'status (concat (propertize "●" 'face 'success) " Incoming: logged in\n"
                                               "● Outgoing: refused"))
            (should (= drawn 2))
            ;; Not drawn again: its fields and point are as they were.
            (should (eq (alist-get 'address lispm-ui-form--widgets) field))
            (should (= (point) here))
            (should (string-match-p (concat "^ | Status: ● Incoming: logged in *|\n | *● Outgoing: refused *|\n"
                                            " | *Both *|\n | *servers\\. *|\n | Also: One *|$")
                                    (buffer-string)))
            (goto-char (point-min))
            (search-forward "●")
            (should (eq (get-text-property (1- (point)) 'face) 'success))
            (goto-char here)
            (insert "ple.com")
            (should (equal (lispm-ui-form-value 'address) "imap.example.com"))
            (lispm-ui-form-set 'also "Two")
            (lispm-ui-form-set 'status "Logging in…")
            (should (string-match-p "^ | Status: Logging in… *|\n | *Both *|\n | *servers\\. *|\n | Also: Two *|$"
                                    (buffer-string)))
            (should (equal (lispm-ui-form-value 'address) "imap.example.com"))
            (lispm-ui-test--form-press 'test)
            (should (= tested 1))
            ;; Not shown, it is kept.
            (lispm-ui-form-set 'hidden "Later")
            (should (equal (lispm-ui-form-value 'hidden) "Later"))
            (should-not (string-match-p "Later" (buffer-string)))
            ;; A status is said, not given.
            (should (equal (lispm-ui-form-values) '((address . "imap.example.com"))))
            ;; Wider than the form, it widens the form, drawn anew.
            (let ((right (plist-get lispm-ui-form--geometry :right)))
              (lispm-ui-form-set 'status (make-string (+ lispm-ui-form-width 10) ?x))
              (should (> (plist-get lispm-ui-form--geometry :right) right))
              (should (string-match-p "Status: x+ *|$" (buffer-string)))
              (should (equal (lispm-ui-form-value 'address) "imap.example.com")))))
      (kill-buffer buffer))))

(defconst lispm-ui-test--classic '("#DDDDDD" "#000000" "#777777" "#6363CE")
  "The colours a classic theme gives a palette.")

(defun lispm-ui-test--images-shown ()
  "The images the current buffer displays, in order."
  (let ((images nil))
    (dotimes (index (- (point-max) (point-min)))
      (let ((display (get-text-property (+ (point-min) index) 'display)))
        (when (and (eq (car-safe display) 'image) (not (eq display (car images))))
          (push display images))))
    (nreverse images)))

(ert-deftest lispm-ui-test-form-undressed ()
  "Until LispM UI has a palette, a form is drawn as text, as it was: no
pictures, no group boxes, its faces its own, nothing drawn focused."
  (let* ((lispm-ui-current-palette nil)
         (buffer (cl-letf (((symbol-function 'widget-image-find)
                            (lambda (image) (and (eq (car-safe image) 'image) image))))
                   (lispm-ui-form "Pet" '((looks :type heading :label "Looks")
                                          (name :type text :label "Name")
                                          (kind :type radio :label "Kind" :choices ((cat . "Cat")))
                                          (avatar :type picture :label "Picture"))))))
    (unwind-protect
        (with-current-buffer buffer
          (should-not (lispm-ui-form-glyph 'button nil "OK"))
          (should-not (lispm-ui-form-group 'side))
          (should-not (lispm-ui-test--images-shown))
          (goto-char (point-min))
          (search-forward "Looks")
          (should (eq (get-text-property (1- (point)) 'face) 'lispm-ui-form-title))
          (should-not face-remapping-alist)
          (should-not (memq #'lispm-ui-form--follow post-command-hook))
          (should (eq (overlay-get (widget-get (alist-get 'name lispm-ui-form--widgets) :field-overlay) 'face)
                      'widget-field)))
      (kill-buffer buffer))))

(ert-deftest lispm-ui-test-form-dressed ()
  "With a palette, a form is drawn in LispM UI's controls and group boxes,
on the chrome's ground, what the keyboard is on drawn focused as it
moves; a check box's or a radio button's picture leaves its centring to
Emacs's widgets.  On a text terminal its controls are text, its group
boxes lines, and its faces its own."
  (let ((lispm-ui-current-palette (apply #'lispm-ui-derive-palette lispm-ui-test--classic)))
    (let ((check (lispm-ui-form-glyph 'check 'on nil))
          (button (lispm-ui-form-glyph 'button 'default "OK")))
      (should (eq (car check) 'image))
      (should-not (plist-member (cdr check) :ascent))
      (should (eq (plist-get (cdr button) :ascent) 'center))
      (should (eq (car (lispm-ui-form-glyph 'picture nil nil)) 'image)))
    (cl-letf (((symbol-function 'widget-image-find)
               (lambda (image) (and (eq (car-safe image) 'image) image))))
      (let ((buffer (lispm-ui-form "Pet" '((looks :type heading :label "Looks")
                                           (name :type text :label "Name")
                                           (cat :type check :label "Cat")))))
        (unwind-protect
            (with-current-buffer buffer
              (should (equal (alist-get 'default face-remapping-alist)
                             `((lispm-ui-list (:background ,(lispm-ui-color :chrome))) default)))
              (should (memq #'lispm-ui-form--follow post-command-hook))
              ;; Its group box, its push buttons and its check box are drawn.
              (should (>= (length (lispm-ui-test--images-shown)) 5))
              ;; It starts in its first field, ringed in the focus colour
              ;; as the command showing it ends.
              (let ((name (widget-get (alist-get 'name lispm-ui-form--widgets) :field-overlay))
                    (cat (alist-get 'cat lispm-ui-form--widgets)))
                (run-hooks 'post-command-hook)
                (should (eq (overlay-get name 'face) 'lispm-ui-field-focused))
                ;; Gone on to the check box, it rings that instead.
                (widget-forward 1)
                (run-hooks 'post-command-hook)
                (should (eq (overlay-get name 'face) 'widget-field))
                (should (eq (widget-at (point)) cat))
                (should (eq (get-text-property (point) 'display) (lispm-ui-form--image 'check 'off nil t)))
                ;; Gone on again, it is drawn plain.
                (widget-forward 1)
                (run-hooks 'post-command-hook)
                (should (eq (get-text-property (widget-get cat :from) 'display)
                            (lispm-ui-form--image 'check 'off nil)))))
          (kill-buffer buffer))))
    (cl-letf (((symbol-function 'lispm-ui-tty-p) (lambda (&optional _) t)))
      (should-not (lispm-ui-form-glyph 'button nil "OK"))
      (should (equal (lispm-ui-form-group 'side) "│"))
      (should (equal (lispm-ui-form-group 'top 20 "Looks") "┌─ Looks ──────────┐"))
      (with-temp-buffer
        (lispm-ui-form--faces)
        (should-not face-remapping-alist)))))

(ert-deftest lispm-ui-test-form-dressed-elsewhere ()
  "A form an application draws with Emacs's widgets itself is dressed as
LispM UI's are once it calls `lispm-ui-form-dress', its controls found
by the properties `lispm-ui-form-control-properties' names, its text
areas white panels."
  (let ((lispm-ui-current-palette (apply #'lispm-ui-derive-palette lispm-ui-test--classic))
        (lispm-ui-form-control-properties '(:lispm-form-control :pet-control)))
    (cl-letf (((symbol-function 'widget-image-find)
               (lambda (image) (and (eq (car-safe image) 'image) image))))
      (with-temp-buffer
        (widget-insert "Notes:\n")
        (let ((notes (widget-create 'text :format "%v" :value "Sits.\n"))
              (check (progn (widget-insert "\n")
                            (widget-create 'toggle :format "%[%v%]" :on "[X]" :off "[ ]"
                                           :on-glyph (lispm-ui-form-glyph 'check 'on nil)
                                           :off-glyph (lispm-ui-form-glyph 'check 'off nil)
                                           :pet-control 'check :value t))))
          (widget-insert "\n")
          (widget-setup)
          (lispm-ui-form-dress)
          (should (assq 'default face-remapping-alist))
          (should (eq (overlay-get (widget-get notes :field-overlay) 'face) 'lispm-ui-form-text-area))
          (goto-char (widget-get check :from))
          (run-hooks 'post-command-hook)
          (should (eq (get-text-property (point) 'display) (lispm-ui-form--image 'check 'on nil t))))))))

(ert-deftest lispm-ui-test-form-redrawn ()
  "Every form is drawn again when the palette changes, once what shows
LispM UI has set its faces in it, its faces remapped to the new colours,
and when the language changes."
  (should (memq #'lispm-ui-form-redraw-all lispm-ui-language-changed-hook))
  (let* ((buffer (lispm-ui-form "Pet" '((name :type text :label "Name"))))
         (hook (default-toplevel-value 'lispm-ui-palette-changed-hook)))
    (unwind-protect
        (lispm-ui-test--with-theme '("#282a36" "#f8f8f2" "#6272a4" "#bd93f9")
          (let ((order nil))
            (setq lispm-ui-palette-changed-hook hook)
            (add-hook 'lispm-ui-palette-changed-hook (lambda () (push 'faces order)))
            (let ((lispm-ui-form-drawn-hook (cons (lambda () (push 'drawn order)) lispm-ui-form-drawn-hook)))
              (lispm-ui-palette-update))
            (should (equal (nreverse order) '(faces drawn)))
            (with-current-buffer buffer
              (should (equal (alist-get 'default face-remapping-alist)
                             '((lispm-ui-list (:background "#1e2028")) default))))))
      (kill-buffer buffer))))

(ert-deftest lispm-ui-test-form-former-names ()
  "A program written for LispM's forms before they moved here works by
their former names: the functions, the variables that dress them, its
buffer's own, the faces, and the mode, as `derived-mode-p' asks."
  (require 'lispm-form)
  (let* ((drawn 0)
         (lispm-form-drawn-hook (list (lambda () (setq drawn (1+ drawn)))))
         (buffer (lispm-form "Pet" '((name :type text :label "Name" :value "Rex")))))
    (unwind-protect
        (with-current-buffer buffer
          (should (eq major-mode 'lispm-ui-form-mode))
          (should (derived-mode-p 'lispm-form-mode))
          (should (= drawn 1))
          (should (equal lispm-form--title "Pet"))
          (should (equal (lispm-form-value 'name) "Rex"))
          (should (assq 'name lispm-form--widgets))
          (should (eq (widget-get (alist-get 'name lispm-form--widgets) :lispm-form-key) 'name))
          (should (equal (lispm-form-values) '((name . "Rex"))))
          (should (memq 'buttons lispm-form-types))
          (should (eq (get 'lispm-form-help 'face-alias) 'lispm-ui-form-help))
          (lispm-form-redraw)
          (should (= drawn 2)))
      (kill-buffer buffer))))

;;;; lispm-ui-ask

(ert-deftest lispm-ui-test-ask-in-minibuffer ()
  "Without an interface drawing them, an alert is a letter a button in the
minibuffer, quitting choosing Cancel; a question to agree to, `yes-or-no-p';
choices, completion; a file, `read-file-name', never in a dialog box."
  (let ((buttons '(("Don’t Save" discard nil) ("Cancel" cancel cancel) ("Save" save default)))
        (lispm-ui-alert-function nil)
        (lispm-ui-choose-function nil)
        (lispm-ui-choose-file-function nil)
        (asked nil))
    (should (equal (lispm-ui--alert-keys buttons) '((?d "Don’t Save" discard) (?c "Cancel" cancel)
                                                    (?s "Save" save))))
    (cl-letf (((symbol-function 'read-multiple-choice) (lambda (&rest _) '(?s "Save"))))
      (should (eq (lispm-ui-alert 'caution "Save?" buttons) 'save)))
    (cl-letf (((symbol-function 'read-multiple-choice) (lambda (&rest _) (signal 'quit nil))))
      (should (eq (lispm-ui-alert 'caution "Save?" buttons) 'cancel)))
    (cl-letf (((symbol-function 'yes-or-no-p) (lambda (prompt) (push (list prompt use-dialog-box) asked) t)))
      (should (lispm-ui-confirm "Delete Ada?" "Her memory goes too." "Delete"))
      (should (equal asked '(("Delete Ada? Her memory goes too. " nil)))))
    (cl-letf (((symbol-function 'completing-read) (lambda (&rest _) "Big")))
      (should (equal (lispm-ui-choose '((small . "Small") (big . "Big")) 'small) '(big))))
    (cl-letf (((symbol-function 'read-file-name)
               (lambda (prompt directory &rest _) (push (list prompt directory use-dialog-box) asked)
                 (expand-file-name "lispm-ui.el" lispm-ui-directory))))
      (setq asked nil)
      (should (equal (lispm-ui-choose-file :directory lispm-ui-directory)
                     (expand-file-name "lispm-ui.el" lispm-ui-directory)))
      (should (equal asked `(("Choose a File: " ,lispm-ui-directory nil)))))))

(ert-deftest lispm-ui-test-ask-drawn ()
  "An interface drawing what is asked is called with what was asked, and
its answer is the answer; a question to agree to is an alert, Cancel
beside the default button its ACTION names."
  (let* ((called nil)
         (lispm-ui-alert-function
          (lambda (&rest args)
            (push (cons 'alert args) called)
            (nth 1 (seq-find (lambda (button) (eq (nth 2 button) 'default)) (nth 2 args)))))
         (lispm-ui-choose-function (lambda (&rest args) (push (cons 'choose args) called) '(big)))
         (lispm-ui-choose-file-function (lambda (&rest args) (push (cons 'file args) called) "/tmp/ada.png")))
    (should (eq (lispm-ui-alert 'note "Done." '(("OK" ok default))) 'ok))
    (should (lispm-ui-confirm "Delete Ada?" nil "Delete"))
    (should (equal (car called) '(alert caution "Delete Ada?" (("Cancel" cancel cancel) ("Delete" agree default))
                                        nil)))
    (should (equal (lispm-ui-choose '((big . "Big")) nil 1 "Size") '(big)))
    (should (equal (car called) '(choose ((big . "Big")) nil 1 "Size")))
    (should (equal (lispm-ui-choose-file :title "Choose a Picture" :directory "/tmp/" :preview t) "/tmp/ada.png"))
    (should (equal (car called) '(file :title "Choose a Picture" :file nil :directory "/tmp/"
                                       :predicate nil :preview t)))))

(ert-deftest lispm-ui-test-confirm-escape ()
  "Escape never agrees to a question: its Cancel is worth something, as an
alert taking a Cancel worth nil for none is dismissed by its default."
  (let* ((lispm-ui-alert-function
          (lambda (_icon _message buttons _detail)
            ;; Escape, as an alert with no Cancel is dismissed by its default.
            (let ((value (lambda (role) (nth 1 (seq-find (lambda (button) (eq (nth 2 button) role))
                                                         buttons)))))
              (or (funcall value 'cancel) (funcall value 'default))))))
    (should-not (lispm-ui-confirm "Throw this note away?" "Its text will be lost." "Throw Away"))
    (should-not (lispm-ui-confirm "Delete Ada?"))))

;;;; lispm-ui-file-dialog

(defun lispm-ui-test--classic-palette ()
  "Return the palette a classic theme gives."
  (lispm-ui-derive-palette "#DDDDDD" "#000000" "#777777" "#6363CE"))

(defmacro lispm-ui-test--with-pictures (&rest body)
  "Run BODY with `folder' a folder of pictures and others: ada.png,
bob.jpg, notes.txt, a hidden .secret.png and a folder albums holding
cover.png, ada.png the latest; `picture-p' takes the pictures."
  (declare (indent 0))
  `(let* ((folder (file-name-as-directory (make-temp-file "lispm-ui-file-dialog" t)))
          (picture-p (lambda (file) (string-match-p "\\.\\(png\\|jpg\\)\\'" file)))
          (lispm-ui-choose-recent nil))
     (unwind-protect
         (progn
           (make-directory (expand-file-name "albums" folder))
           (dolist (file '("bob.jpg" "notes.txt" ".secret.png" "albums/cover.png" "ada.png"))
             (write-region "" nil (expand-file-name file folder) nil 'silent))
           (set-file-times (expand-file-name "bob.jpg" folder) (time-subtract nil 86400))
           (set-file-times (expand-file-name "albums" folder) (time-subtract nil 3600))
           ,@body)
       (delete-directory folder t))))

(defmacro lispm-ui-test--with-file-dialog-keys (&rest body)
  "Run BODY where `lispm-ui-file-dialog' reads the events queued in
`unread-command-events', its dialog drawn nowhere.  In BODY, `shown'
holds each state of the dialog drawn, the latest first."
  (declare (indent 0))
  `(let ((shown nil))
     (cl-letf (((symbol-function 'lispm-ui-popup-graphic-p) (lambda () t))
               ;; The events queued, and no waiting for more.
               ((symbol-function 'lispm-ui-modal-read-event)
                (lambda (&optional _timeout)
                  (or (pop unread-command-events) (error "The dialog waits for more events"))))
               ((symbol-function 'lispm-ui-popup-make-frame) (lambda (&rest _) 'dialog))
               ((symbol-function 'lispm-ui-file-dialog--show)
                (lambda (_frame dialog)
                  (push (list (lispm-ui-file-dialog--dialog-directory dialog)
                              (car (lispm-ui-file-dialog--item dialog))
                              (lispm-ui-file-dialog--dialog-pressed dialog))
                        shown)))
               ((symbol-function 'lispm-ui-popup-set-size) #'ignore)
               ((symbol-function 'lispm-ui-popup-show) #'ignore)
               ((symbol-function 'lispm-ui-popup-dispose) #'ignore)
               ((symbol-function 'sit-for) #'ignore)
               ((symbol-function 'redisplay) #'ignore))
              ,@body)))

(ert-deftest lispm-ui-test-file-dialog-keys ()
  "The dialog choosing a file lists a folder's folders and the files it may
choose, hidden ones aside, by name; the keyboard selects, opens folders,
goes up, selects by the letters typed, chooses with Return, which
blinks the default button, and cancels with Escape or C-g.  The file
chosen is remembered among the recent ones."
  (lispm-ui-test--with-pictures
    (lispm-ui-test--with-file-dialog-keys
      (cl-flet ((choose (events &rest args)
                  (let ((unread-command-events events))
                    (apply #'lispm-ui-file-dialog :directory folder :predicate picture-p args))))
        (should (equal (choose '(return)) (expand-file-name "ada.png" folder)))
        (should (equal (car lispm-ui-choose-recent) (expand-file-name "ada.png" folder)))
        ;; Return blinked the default button.
        (should (seq-find (lambda (state) (eq (nth 2 state) 'choose)) shown))
        ;; Into albums, and its picture chosen.
        (should (equal (choose '(?\C-n return return)) (expand-file-name "albums/cover.png" folder)))
        ;; Into albums and up again, albums selected, then the next.
        (should (equal (choose '(?\C-n ?\C-f ?\d ?\C-n return)) (expand-file-name "bob.jpg" folder)))
        (should (equal (choose '(?b return)) (expand-file-name "bob.jpg" folder)))
        (should (equal (choose '(?\M-> ?\C-p return return)) (expand-file-name "albums/cover.png" folder)))
        ;; It opens on the file given, selected.
        (should (equal (choose '(return) :file (expand-file-name "bob.jpg" folder))
                       (expand-file-name "bob.jpg" folder)))
        ;; Unhandled events such as `switch-frame' do not redraw the dialog.
        (setq shown nil)
        (should-not (choose '((switch-frame dialog) header-line escape)))
        (should (= (length shown) 1))
        (should-not (choose '(escape)))
        (should-not (choose '(?\C-n ?\C-g)))))))

(ert-deftest lispm-ui-test-file-dialog-items ()
  "The dialog's list holds the folders and the files it may choose, sorted
by name or by date, the latest first, either way turned over; what is
selected stays selected as the order changes."
  (lispm-ui-test--with-pictures
    (let ((dialog (lispm-ui-file-dialog--make-dialog :predicate picture-p)))
      (lispm-ui-file-dialog--go dialog folder)
      (should (equal (mapcar #'car (lispm-ui-file-dialog--dialog-items dialog)) '("ada.png" "albums" "bob.jpg")))
      (should (equal (mapcar (lambda (item) (nth 2 item)) (lispm-ui-file-dialog--dialog-items dialog)) '(nil t nil)))
      (lispm-ui-file-dialog--select dialog 2)
      (setf (lispm-ui-file-dialog--dialog-sort dialog) 'date)
      (lispm-ui-file-dialog--sort dialog)
      (should (equal (mapcar #'car (lispm-ui-file-dialog--dialog-items dialog)) '("ada.png" "albums" "bob.jpg")))
      (setf (lispm-ui-file-dialog--dialog-descending dialog) t)
      (lispm-ui-file-dialog--sort dialog)
      (should (equal (mapcar #'car (lispm-ui-file-dialog--dialog-items dialog)) '("bob.jpg" "albums" "ada.png")))
      (should (equal (car (lispm-ui-file-dialog--item dialog)) "bob.jpg"))
      ;; Names sort whatever their case, the numbers in them counted.
      (make-directory (expand-file-name "Avatars" folder))
      (dolist (file '("Zed.png" "z10.png" "z9.png"))
        (write-region "" nil (expand-file-name file folder) nil 'silent))
      (setf (lispm-ui-file-dialog--dialog-sort dialog) 'name
            (lispm-ui-file-dialog--dialog-descending dialog) nil)
      (lispm-ui-file-dialog--go dialog folder)
      (should (equal (mapcar #'car (lispm-ui-file-dialog--dialog-items dialog))
                     '("ada.png" "albums" "Avatars" "bob.jpg" "z9.png" "z10.png" "Zed.png")))
      ;; Today's and yesterday's dates are said so.
      (should (equal (lispm-ui-file-dialog--date nil) "Today"))
      (should (equal (lispm-ui-file-dialog--date (time-subtract nil 86400)) "Yesterday")))))

(ert-deftest lispm-ui-test-file-dialog-mouse ()
  "The dialog's parts stand where it draws them and answer the mouse: a
click selects a row, a double click opens a folder, a heading sorts by
its column, the sort-direction button turns the order over, and the
scroll bar's arrows and track scroll the list."
  (lispm-ui-test--with-pictures
    (let* ((lispm-ui-current-palette (lispm-ui-test--classic-palette))
           (dialog (lispm-ui-file-dialog--make-dialog :predicate picture-p))
           (layout (lispm-ui-file-dialog--layout)))
      (dotimes (i 20)
        (write-region "" nil (expand-file-name (format "z%02d.png" i) folder) nil 'silent))
      (lispm-ui-file-dialog--go dialog folder)
      (cl-flet ((click (part &optional dx dy double)
                  (pcase-let ((`(,x ,y ,_ ,_) (plist-get layout part)))
                    (cl-letf (((symbol-function 'lispm-ui-modal-over)
                               (lambda (event _frame) (event-start event))))
                      (lispm-ui-file-dialog--click
                       'dialog dialog
                       (list (if double 'double-down-mouse-1 'down-mouse-1)
                             (list (selected-window) 1 (cons (+ x (or dx 0)) (+ y (or dy 0))) 0)))))))
        ;; The parts do not overlap: the list and the preview, the buttons.
        (pcase-let ((`(,lx ,_ ,lw ,_) (plist-get layout :list))
                    (`(,px ,_ ,pw ,_) (plist-get layout :preview))
                    (`(,cx ,_ ,cw ,_) (plist-get layout :cancel))
                    (`(,ox ,_ ,ow ,_) (plist-get layout :choose)))
          (should (< (+ lx lw) px))
          (should (< (+ cx cw) ox))
          (should (<= (+ ox ow 3) (+ px pw)))
          (should (<= (+ px pw) (plist-get layout :width))))
        (should (eq (lispm-ui-file-dialog--hit dialog layout (+ (nth 0 (plist-get layout :cancel)) 5)
                                               (+ (nth 1 (plist-get layout :cancel)) 5))
                    'cancel))
        ;; The third row selected, then albums opened with a double click.
        (click :rows 40 (+ 5 (* 2 lispm-ui-file-dialog-row-height)))
        (should (equal (car (lispm-ui-file-dialog--item dialog)) "bob.jpg"))
        (click :rows 40 (+ 5 lispm-ui-file-dialog-row-height) t)
        (should (string-suffix-p "albums/" (lispm-ui-file-dialog--dialog-directory dialog)))
        (lispm-ui-file-dialog--up dialog)
        ;; The Date Modified heading sorts by date, the latest first.
        (click :header (- (nth 2 (plist-get layout :header)) 30) 5)
        (should (eq (lispm-ui-file-dialog--dialog-sort dialog) 'date))
        (click :header (- (nth 2 (plist-get layout :header)) 5) 5)
        (should (lispm-ui-file-dialog--dialog-descending dialog))
        (click :header 20 5)
        (should (eq (lispm-ui-file-dialog--dialog-sort dialog) 'name))
        ;; The scroll bar's down arrow scrolls a row, the track a page.
        (pcase-let* ((`(,_ ,_ ,_ ,height) (plist-get layout :scroll))
                     (bar (lispm-ui-scroll-layout height)))
          (setf (lispm-ui-file-dialog--dialog-top dialog) 0)
          (click :scroll 5 (+ (plist-get bar :down) 5))
          (should (= (lispm-ui-file-dialog--dialog-top dialog) 1))
          (click :scroll 5 (+ (plist-get bar :up) 5))
          (should (= (lispm-ui-file-dialog--dialog-top dialog) 0))
          (click :scroll 5 (- (plist-get bar :up) 3))
          (should (= (lispm-ui-file-dialog--dialog-top dialog) lispm-ui-file-dialog-rows)))))))

(ert-deftest lispm-ui-test-file-dialog-drawn ()
  "The dialog is drawn as one image as wide and tall as its layout says,
its title, headings, items and buttons on it."
  (lispm-ui-test--with-pictures
    (let* ((lispm-ui-current-palette (lispm-ui-test--classic-palette))
           (dialog (lispm-ui-file-dialog--make-dialog :title "Choose a Picture" :predicate picture-p :preview t))
           (layout (lispm-ui-file-dialog--layout)))
      (lispm-ui-file-dialog--go dialog folder)
      (let ((text (with-temp-buffer
                    (svg-print (lispm-ui-file-dialog-draw dialog lispm-ui-current-palette))
                    (buffer-string))))
        (should (string-match-p (format "width=\"%d\"" (plist-get layout :width)) text))
        (dolist (word '("Choose a Picture" "Name" "Date Modified" "ada.png" "albums" "bob.jpg" "Cancel" "Choose"))
          (should (string-search word text)))
        (should-not (string-search "notes.txt" text))))))

(ert-deftest lispm-ui-test-file-dialog-ink ()
  "The selected row's name is drawn in the dialog's ink for it, on the
outline, the others' in the text colour, though a palette colours the
face their names are measured in."
  (lispm-ui-test--keeping-faces '(lispm-ui-list)
    (set-face-attribute 'lispm-ui-list nil :foreground "#123456")
    (let* ((palette (apply #'lispm-ui-derive-palette lispm-ui-test--classic))
           (lispm-ui-current-palette palette)
           (lispm-ui-choose-recent nil)
           (dialog (lispm-ui-file-dialog--make-dialog
                    :title "Choose a Picture" :directory "/Pictures/Holidays/"
                    :items `(("albums" "/Pictures/Holidays/albums" t ,(current-time))
                             ("ada.png" "/Pictures/Holidays/ada.png" nil ,(current-time)))
                    :selected 1))
           (fills (lispm-ui-test--text-fills (lispm-ui-file-dialog-draw dialog palette))))
      (should-not (equal (lispm-ui-grey palette #xFF) (plist-get palette :text)))
      (should (equal (alist-get "ada.png" fills nil nil #'equal) (lispm-ui-grey palette #xFF)))
      (should (equal (alist-get "albums" fills nil nil #'equal) (plist-get palette :text))))))

(ert-deftest lispm-ui-test-file-dialog-fallback ()
  "Where no dialog can be drawn, the file is read in the minibuffer, never
in the system's own panel, among the files the dialog would list."
  (lispm-ui-test--with-pictures
    (let ((asked nil))
      (cl-letf (((symbol-function 'read-file-name)
                 (lambda (_prompt directory _default _mustmatch _initial predicate)
                   (push (list directory use-dialog-box (funcall predicate (expand-file-name "notes.txt" folder))
                               (and (funcall predicate (expand-file-name "ada.png" folder)) t))
                         asked)
                   (expand-file-name "ada.png" folder))))
        (should (equal (lispm-ui-file-dialog :directory folder :predicate picture-p)
                       (expand-file-name "ada.png" folder)))
        (should (equal asked `((,folder nil nil t))))))))

(ert-deftest lispm-ui-test-file-dialog-by-default ()
  "LispM UI's dialog chooses a file unless an interface shows its own;
where it cannot be drawn, without a palette or on a text terminal, the
minibuffer asks.  The files chosen lately are kept from one session to
the next with savehist."
  (should (eq (default-value 'lispm-ui-choose-file-function) #'lispm-ui-file-dialog))
  (let ((lispm-ui-current-palette nil)
        (asked nil))
    (cl-letf (((symbol-function 'read-file-name)
               (lambda (&rest _) (setq asked t) (expand-file-name "missing" temporary-file-directory))))
      (should-not (lispm-ui-choose-file :directory temporary-file-directory))
      (should asked)))
  ;; A form's picture is chosen so too, the dialog titled for a picture
  ;; and previewing it.
  (let* ((asked nil)
         (lispm-ui-choose-file-function (lambda (&rest args) (setq asked args) "/tmp/ada.png")))
    (should (eq (default-value 'lispm-ui-form-choose-file-function) #'lispm-ui-form-choose-file))
    (should (equal (lispm-ui-form-choose-file 'picture "Picture" "/tmp/bob.png" #'ignore) "/tmp/ada.png"))
    (should (equal asked '(:title "Choose a Picture" :file "/tmp/bob.png" :directory "/tmp/"
                                  :predicate ignore :preview t))))
  (require 'savehist)
  (should (memq 'lispm-ui-choose-recent savehist-additional-variables)))

;;;; lispm-ui-i18n

(defun lispm-ui-test--messages ()
  "Return the messages LispM UI's code gives to translate; see
`lispm-kit-i18n-messages'."
  (let* ((finder-dir (expand-file-name "../builtin/finder" lispm-ui-test--directory))
         (finder-files (when (file-directory-p finder-dir)
                         (directory-files finder-dir t "\\.el\\'")))
         (files (append (lispm-ui-test--source-files) finder-files)))
    (lispm-kit-i18n-messages files
                             :tr '(lispm-ui-tr lispm-finder-tr)
                             :tr-n '(lispm-ui-tr-n lispm-finder-tr-n)
                             :tr-in '(lispm-ui-tr-in lispm-finder-tr-in)
                             :tr-noop '(lispm-ui-tr-noop lispm-finder-tr-noop)
                             :format-time '(lispm-ui-format-time lispm-finder-format-time))))

(ert-deftest lispm-ui-test-i18n-translates-every-message ()
  "Every language but English translates every message the code gives,
a plural in as many forms as the language has; no catalog holds a
message the code no longer gives, and each says its language's name."
  (let ((messages (lispm-ui-test--messages)))
    (should (> (hash-table-count messages) 10))
    (should-not (lispm-kit-i18n-problems 'lispm-ui messages '(nameless stale missing)))))

(ert-deftest lispm-ui-test-i18n-keeps-arguments ()
  "A translation takes the arguments its message takes, in any order; a
time format, its own."
  (should-not (lispm-kit-i18n-problems 'lispm-ui (lispm-ui-test--messages) '(arguments))))

(ert-deftest lispm-ui-test-i18n-english-spelling ()
  "The code's English spells as Britain does: American English changes
every message spelled so, and British English every one spelled the
American way; neither keeps the other's spelling."
  (should-not (lispm-kit-i18n-problems 'lispm-ui (lispm-ui-test--messages)
                                       '(spelled-as-written spelling))))

(ert-deftest lispm-ui-test-i18n-translates ()
  "LispM UI's words show in the language it speaks, from its own
catalogs, which LispM Kit reads as the domain `lispm-ui'; a message
missing from them shows as written."
  (let ((lispm-ui-language 'fr))
    (should (eq (lispm-ui-current-language) 'fr))
    (should (equal (lispm-ui-tr "Cancel") "Annuler"))
    (should (equal (lispm-ui-tr "%s: fill this in" "Nom") "Nom : à remplir"))
    (should (equal (lispm-ui-tr (lispm-ui-tr-noop "Cancel")) "Annuler"))
    (should (equal (lispm-ui-tr "Not in the catalog") "Not in the catalog"))
    (should (equal (lispm-ui-tr-n "%d item" "%d items" 2) "2 éléments"))
    (should (equal (lispm-ui-tr-n "%d thing" "%d things" 2) "2 things"))
    (should (equal (lispm-ui-language-name 'fr) "Français")))
  (should (equal (lispm-ui-i18n-catalog-file 'de) (expand-file-name "i18n/de.eld" lispm-ui-directory))))

(ert-deftest lispm-ui-test-i18n-catalogs ()
  "Each language's catalog names it in itself."
  (should (equal (mapcar #'lispm-ui-language-name '(de fr ja zh-Hans zh-Hant))
                 '("Deutsch" "Fran\u00e7ais" "\u65e5\u672c\u8a9e" "\u7b80\u4f53\u4e2d\u6587"
                   "\u7e41\u9ad4\u4e2d\u6587"))))

(ert-deftest lispm-ui-test-i18n-language ()
  "The language spoken is `lispm-ui-language', else that of the program
showing LispM UI, a language it speaks, else the computer's."
  (cl-letf (((symbol-function 'lispm-kit-system-language) (lambda () 'zh-Hant)))
    (let ((lispm-ui-language nil)
          (lispm-ui-language-functions nil))
      (should (eq (lispm-ui-current-language) 'zh-Hant))
      (let ((lispm-ui-language-functions (list #'ignore (lambda () 'de))))
        (should (eq (lispm-ui-current-language) 'de))
        (let ((lispm-ui-language 'fr))
          (should (eq (lispm-ui-current-language) 'fr))))
      ;; A program's language LispM UI does not speak is not followed.
      (let ((lispm-ui-language-functions (list (lambda () 'en))))
        (should (eq (lispm-ui-current-language) 'zh-Hant))))))

(ert-deftest lispm-ui-test-i18n-language-changed ()
  "Setting `lispm-ui-language' runs `lispm-ui-language-changed-hook' once
the command ends, when the language spoken changes; so does a program
saying its language changed, unless `lispm-ui-language' chooses one."
  (let ((lispm-ui-language 'en-US)
        (lispm-ui-language-changed-hook nil)
        (drawn 0))
    (cl-letf (((symbol-function 'lispm-kit-system-language) (lambda () 'ja)))
      (add-hook 'lispm-ui-language-changed-hook (lambda () (setq drawn (1+ drawn))))
      (unwind-protect
          (progn
            (setq lispm-ui-language 'de)
            (should (lispm-ui-test--wait (lambda () (= drawn 1)) 1))
            (setq lispm-ui-language 'de)
            (accept-process-output nil 0.05)
            (should (= drawn 1))
            (lispm-ui-language-changed)
            (should (= drawn 1))
            (setq lispm-ui-language nil)
            (should (lispm-ui-test--wait (lambda () (= drawn 2)) 1))
            (lispm-ui-language-changed)
            (should (= drawn 3)))
        (setq lispm-ui-language 'en-US)))))

(defun lispm-ui-test-report-catalogs ()
  "Print, for each language, the messages its catalog lacks and those it
holds no longer.  Run with `make i18n'."
  (lispm-kit-i18n-report 'lispm-ui (lispm-ui-test--messages)))

(ert-deftest lispm-ui-test-tabs-text-wrap-width-and-actions ()
  "Narrow text rows preserve each tab action, order and selected face."
  (let ((lispm-ui-current-palette '(:muted "grey")) activated)
    (cl-letf (((symbol-function 'lispm-ui-tty-p) (lambda (&optional _) t)))
      (let* ((tabs (mapcar (lambda (label)
                            (list label (equal label "Work")
                                  'button (make-symbol "tab") 'category 'default-button
                                  'keymap button-map 'lispm-ui-label label
                                  'action (lambda (_) (setq activated label))))
                          '("Work" "Mailbox" "Character")))
             (original (copy-tree tabs))
             (text (lispm-ui-tabs tabs 15)))
        (should (equal original tabs))
        (should (= (lispm-ui-tabs-width '("Work" "Mailbox" "Character")) 30))
        (should (= (length (split-string text "\n")) 2))
        (dolist (row (split-string text "\n")) (should (= (string-width row) 15)))
        (with-temp-buffer
          (insert text)
          (goto-char (point-min))
          (let ((position (text-property-any (point-min) (point-max) 'lispm-ui-label "Character")))
            ;; `text-property-any' uses eq: labels above are retained verbatim.
            (unless position
              (setq position (text-property-search-forward 'lispm-ui-label "Character" #'equal))
              (setq position (prop-match-beginning position)))
            (push-button position)
            (should (equal activated "Character"))))))))

(ert-deftest lispm-ui-test-tabs-graphical-width-and-properties ()
  "Graphical rows fit their requested width without losing hit targets."
  (let (drawn)
    (cl-letf (((symbol-function 'lispm-ui-tty-p) (lambda (&optional _) nil))
              ((symbol-function 'lispm-ui-text-width) (lambda (text &optional _) (* 7 (length text))))
              ((symbol-function 'lispm-ui-text-fit)
               (lambda (text width &optional _) (substring text 0 (min (length text) (/ width 7)))))
              ((symbol-function 'lispm-ui-image) (lambda (_key draw) (funcall draw)))
              ((symbol-function 'lispm-ui-draw-tab)
               (lambda (_palette label width &rest _) (push label drawn) (list 'tab width)))
              ((symbol-function 'lispm-ui-draw-tab-edge)
               (lambda (_palette width) (list 'edge width))))
      (let ((row (lispm-ui-tabs '(("Work" t lispm-ui-label work)
                                  ("Mailbox" nil lispm-ui-label mailbox)
                                  ("Character" nil lispm-ui-label character)) 110)))
        (should (= (length drawn) 3))
        (should (= (length (split-string row "\n")) 2))
        (dolist (line (split-string row "\n"))
          (let ((sum 0))
            (dotimes (position (length line))
              (cl-incf sum (cadr (get-text-property position 'display line))))
            (should (= sum 110))))
        (dolist (label '(work mailbox character))
          (should (text-property-any 0 (length row) 'lispm-ui-label label row)))))))

(ert-deftest lispm-ui-test-tabs-cache-follows-look-with-unchanged-palette ()
  "Tab and pane-edge images follow the look without losing cache reuse."
  (let ((lispm-ui--images (make-hash-table :test #'equal))
        (lispm-ui-current-palette '(:chrome "grey"))
        (lispm-ui-palette-generation 0)
        tabs-drawn edges-drawn)
    (cl-letf (((symbol-function 'lispm-ui-tty-p) (lambda (&optional _) nil))
              ((symbol-function 'lispm-ui-text-width)
               (lambda (text &optional _) (* 7 (length text))))
              ((symbol-function 'lispm-ui-svg-image) #'identity)
              ((symbol-function 'lispm-ui-draw-tab)
               (lambda (_palette _label width &rest _)
                 (push lispm-ui-look tabs-drawn)
                 (list 'tab lispm-ui-look width)))
              ((symbol-function 'lispm-ui-draw-tab-edge)
               (lambda (_palette width)
                 (push lispm-ui-look edges-drawn)
                 (list 'edge lispm-ui-look width))))
      (let* ((classic (let ((lispm-ui-look 'classic))
                        (lispm-ui-tabs '(("Work" t)) 100)))
             (alternate (let ((lispm-ui-look 'test-alternate))
                          (lispm-ui-tabs '(("Work" t)) 100)))
             (again (let ((lispm-ui-look 'classic))
                      (lispm-ui-tabs '(("Work" t)) 100))))
        ;; Check all rendered segments, including the leading, between-tab
        ;; and trailing edges; the palette, label and geometry stayed fixed.
        (dotimes (position (length classic))
          (let ((first (get-text-property position 'display classic))
                (other (get-text-property position 'display alternate)))
            (should (eq (cadr first) 'classic))
            (should (eq (cadr other) 'test-alternate))
            (should-not (eq first other))
            (should (eq first (get-text-property position 'display again)))))
        (should (equal (nreverse tabs-drawn) '(classic test-alternate)))
        (should (= (cl-count 'classic edges-drawn) 3))
        (should (= (cl-count 'test-alternate edges-drawn) 3))))))

(ert-deftest lispm-ui-test-tabs-drawing-and-empty-row ()
  "Tabs draw the pane edge with both active and inactive geometry."
  (let ((palette (lispm-ui-derive-palette "#cccccc" "#000000" "#777777" "#0000ff")))
    (dolist (active '(nil t))
      (let ((svg (lispm-ui-draw-tab palette "Work" 80 :front active)))
        (should (= (dom-attr svg 'width) 80))
        (should (= (dom-attr svg 'height) 24))))
    (should (equal (lispm-ui-tabs nil 100) ""))))

(ert-deftest lispm-ui-test-file-dialog-directory-only ()
  "When `:predicate' is `file-directory-p', the file dialog chooses the
selected folder or the current folder, while right-arrow or double-click
still enters a folder."
  (lispm-ui-test--with-pictures
    (lispm-ui-test--with-file-dialog-keys
      (cl-flet ((choose (events)
                  (let ((unread-command-events events))
                    (lispm-ui-file-dialog :directory folder
                                          :predicate #'file-directory-p))))
        ;; Return chooses the selected folder (albums).
        (should (equal (choose '(return))
                       (file-name-as-directory (expand-file-name "albums" folder))))
        ;; C-f enters albums, then Return chooses albums itself (since it has no subfolders).
        (should (equal (choose '(?\C-f return))
                       (file-name-as-directory (expand-file-name "albums" folder))))))))

(ert-deftest lispm-ui-test-gui-vs-keyboard-interception ()
  "GUI-initiated actions route prompts to LispM UI's alert, menu, form and
file dialogs, whereas native keyboard commands are not intercepted."
  (let ((lispm-ui-intercept-in-tests t)
        (lispm-ui-current-palette (lispm-ui-test--classic-palette))
        (calls nil))
    (unwind-protect
        (cl-letf (((symbol-function 'lispm-ui-popup-available-p) (lambda () t))
                  ((symbol-function 'lispm-ui-popup-graphic-p) (lambda () t))
                  ((symbol-function 'lispm-ui-alert)
                   (lambda (icon message buttons &optional _detail)
                     (push (list 'alert icon message) calls)
                     (nth 1 (seq-find (lambda (b) (eq (nth 2 b) 'default)) buttons))))
                  ((symbol-function 'lispm-ui-choose)
                   (lambda (choices &optional value _pos label)
                     (push (list 'choose label (mapcar #'car choices) value) calls)
                     (list (caar choices))))
                  ((symbol-function 'lispm-ui-choose-file)
                   (lambda (&rest args)
                     (push (cons 'file args) calls)
                     "/tmp/chosen"))
                  ((symbol-function 'lispm-ui-form-prompt)
                   (lambda (prompt &rest args)
                     (push (cl-list* 'form prompt args) calls)
                     (or (plist-get args :initial)
                         (plist-get args :default)
                         "typed-in-form"))))
          (lispm-ui-intercept-enable)
          ;; 1. GUI action (lispm-ui-in-gui-action = t) is intercepted:
          (let ((lispm-ui-in-gui-action t))
            (should (eq (y-or-n-p "Clear the console? ") t))
            (should (equal (car calls) '(alert caution "Clear the console?")))
            (should (equal (read-string "Model ID: " "gpt-5") "gpt-5"))
            (should (equal (car calls) '(form "Model ID: " :initial "gpt-5" :default nil)))
            (should (equal (read-passwd "API Key: ") "typed-in-form"))
            (should (equal (car calls) '(form "API Key: " :default nil :password t)))
            (should (= (read-number "Port: " 8080) 8080))
            (should (equal (completing-read "Source: " '("LispM" "Emacs") nil t) "LispM"))
            (should (equal (car calls) '(choose "Source" ("LispM" "Emacs") nil)))
            (should (equal (completing-read "Branch: " '("main" "dev") nil nil "feat") "feat"))
            (should (eq (car (car calls)) 'form))
            (should (equal (read-directory-name "Folder: " "/tmp/") "/tmp/chosen"))
            (should (equal (car calls) '(file :title "Folder" :directory "/tmp/" :predicate file-directory-p)))
            (should (equal (read-file-name "Save: " nil nil nil "~/Console.txt") "~/Console.txt"))
            (should (equal (car calls) '(form "Save" :initial "~/Console.txt" :default nil)))
            (should (equal (read-file-name "New file: " "/tmp/" nil nil nil) "/tmp/"))
            (should (equal (car calls) '(form "New file" :initial "/tmp/" :default nil)))
            (should (stringp (completing-read "Select project: " '("/tmp/" "... (choose a dir)") nil t)))
            (should (eq (car (car calls)) 'form))
            (should (plist-get (cddr (car calls)) :choose-directory)))
          ;; 2. Native keyboard operation (lispm-ui-in-gui-action = nil, key event) is NOT intercepted:
          (setq calls nil)
          (let ((lispm-ui-in-gui-action nil)
                (lispm-ui--command-from-mouse nil)
                (last-input-event ?x)
                (last-command-event ?x))
            (should-not (lispm-ui-gui-action-p))
            ;; Field echo runs for keyboard, skipped for GUI:
            (let ((lispm-ui-in-gui-action t))
              (should (lispm-ui-gui-action-p)))))
      (lispm-ui-intercept-disable))))

(ert-deftest lispm-ui-test-review-regressions ()
  "Verify fixes for keymap isolation, 2-button alert widening, `read-passwd'
confirm, `completing-read' `require-match', `~'-prefixed filenames, and
>=200 character text fields."
  ;; 1. 2-button alert without apart button widens when right buttons would cross x=16:
  (let ((lispm-ui-current-palette (lispm-ui-test--classic-palette)))
    (cl-letf (((symbol-function 'lispm-ui-push-button-width)
               (lambda (label) (+ 24 (* 6 (length label))))))
      (let* ((buttons (list (list (make-string 30 ?A) 'cancel 'cancel)
                            (list (make-string 30 ?B) 'ok 'default)))
             (layout (lispm-ui-alert-layout "Short" nil buttons)))
        (should (> (plist-get layout :width) lispm-ui-alert-width))
        (dolist (btn (plist-get layout :buttons))
          (should (>= (nth 3 btn) 16))))))
  ;; 2. Literal `~foo' filename in file-dialog is not home-expanded:
  (let ((tmp (make-temp-file "lispm-ui-tilde-" t)))
    (unwind-protect
        (progn
          (with-temp-file (expand-file-name "./~notes.txt" tmp)
            (insert "hi"))
          (let* ((items (lispm-ui-file-dialog--read tmp nil))
                 (item (seq-find (lambda (it) (equal (car it) "~notes.txt")) items)))
            (should item)
            (should (equal (nth 1 item) (expand-file-name "./~notes.txt" tmp)))))
      (delete-directory tmp t)))
  ;; 3. Text field with >= 200 chars preserves trailing space so right border aligns:
  (let* ((lispm-ui-current-palette (lispm-ui-test--classic-palette))
         (long-val (make-string 220 ?x))
         (buffer (cl-letf (((symbol-function 'widget-image-find)
                            (lambda (image) (and (eq (car-safe image) 'image) image))))
                   (lispm-ui-form "Long" `((path :type text :label "Path" :value ,long-val))))))
    (unwind-protect
        (with-current-buffer buffer
          (let ((widget (alist-get 'path lispm-ui-form--widgets)))
            (should (< (widget-field-text-end widget) (widget-field-end widget)))))
      (kill-buffer buffer)))
  ;; 4. `read-passwd' with `confirm' prompts twice and checks equality:
  (let ((prompts nil))
    (cl-letf (((symbol-function 'lispm-ui-gui-action-p) (lambda () t))
              ((symbol-function 'lispm-ui-popup-available-p) (lambda () t))
              ((symbol-function 'lispm-ui-form-prompt)
               (lambda (prompt &rest args)
                 (push prompt prompts)
                 (if (plist-get args :validate)
                     (progn
                       (should (stringp (funcall (plist-get args :validate) "wrong")))
                       (should-not (funcall (plist-get args :validate) "secret"))
                       "secret")
                   "secret"))))
      (should (equal (lispm-ui--intercept-read-passwd #'ignore "Password: " t) "secret"))
      (should (= (length prompts) 2)))))

(ert-deftest lispm-ui-test-lisper-compliance-regressions ()
  "Verify `lispm-ui-form-prompt' submission under mocked `recursive-edit'."
  (let ((lispm-ui-current-palette (lispm-ui-test--classic-palette))
        (opened-buffer nil))
    (cl-letf (((symbol-function 'widget-image-find)
               (lambda (image) (and (eq (car-safe image) 'image) image)))
              (lispm-ui-form-modal-show-function
               (lambda (buffer) (setq opened-buffer buffer) nil))
              ((symbol-function 'recursive-edit)
               (lambda ()
                 (with-current-buffer opened-buffer
                   (lispm-ui-form-submit)))))
      (should (equal (lispm-ui-form-prompt "Name:" :default "Alice") "Alice")))))

;;;; lispm-ui-frp

(ert-deftest lispm-ui-test-frp-signals-and-glitch-free-batch ()
  "Source and derived signals form a glitch-free topological DAG: a diamond
dependency updates once per transaction, effects run after the batch
commits, and disposed effects stop firing."
  (let* ((a (lispm-ui-signal 1))
         (b (lispm-ui-signal-map (lambda (x) (* x 2)) a))
         (c (lispm-ui-signal-map (lambda (x) (+ x 10)) a))
         (computes 0)
         (d (lispm-ui-signal-combine
             (lambda (bv cv)
               (setq computes (1+ computes))
               (+ bv cv))
             (list b c)))
         (observed nil)
         (eff (lispm-ui-effect d (lambda (dv) (push dv observed)))))
    (should (lispm-ui-signal-source-p a))
    (should (lispm-ui-signal-derived-p d))
    (should (= (lispm-ui-signal-get d) 13))
    (should (= computes 1))
    ;; Updating source `a' propagates through `b' and `c' to `d' once (no glitch):
    (lispm-ui-signal-set a 5)
    (should (= (lispm-ui-signal-get d) 25))
    (should (= computes 2))
    (should (equal observed '(25)))
    ;; Multiple updates in a batch trigger downstream computation and effect once:
    (lispm-ui-frp-batch
      (lispm-ui-signal-set a 2)
      (lispm-ui-signal-update a #'+ 8))
    (should (= (lispm-ui-signal-get d) 40))
    (should (= computes 3))
    (should (equal observed '(40 25)))
    ;; Disposing effect prevents further invocations:
    (lispm-ui-effect-dispose eff)
    (lispm-ui-signal-set a 3)
    (should (= (lispm-ui-signal-get d) 19))
    (should (equal observed '(40 25)))
    ;; Setting a derived signal signals `lispm-ui-frp-error':
    (should-error (lispm-ui-signal-set d 0) :type 'lispm-ui-frp-error)))

(defvar lispm-ui-test--watched-var 'alpha)

(ert-deftest lispm-ui-test-frp-select-watch-look-and-list-derive ()
  "Selector lenses, variable watchers, `lispm-ui-look-signal', and
`lispm-ui-list-derive' propagate deterministically without mutating inputs."
  (let* ((state (lispm-ui-signal '(:theme dracula :count 1)))
         (theme-sig (lispm-ui-signal-select :theme state #'eq))
         (theme-hits 0)
         (eff (lispm-ui-effect theme-sig (lambda (_) (setq theme-hits (1+ theme-hits))))))
    (should (eq (lispm-ui-signal-get theme-sig) 'dracula))
    ;; Updating an unrelated key in state does not fire `theme-sig' observers:
    (lispm-ui-signal-set state '(:theme dracula :count 2))
    (should (= theme-hits 0))
    (lispm-ui-signal-set state '(:theme platinum :count 2))
    (should (eq (lispm-ui-signal-get theme-sig) 'platinum))
    (should (= theme-hits 1))
    ;; Alist representation (including leading nil elements and missing keys):
    (lispm-ui-signal-set state '(nil (:theme . win3) (:count . 3)))
    (should (eq (lispm-ui-signal-get theme-sig) 'win3))
    (should-not (lispm-ui-signal-get (lispm-ui-signal-select :missing state)))
    (lispm-ui-effect-dispose eff))
  ;; Variable watcher bridge (supplied source, setq, effect reads updated var, unwatch):
  (setq-default lispm-ui-test--watched-var 'alpha)
  (let* ((supplied (lispm-ui-signal 'init #'eq))
         (var-sig (lispm-ui-signal-watch-variable 'lispm-ui-test--watched-var supplied #'eq))
         (observed nil)
         (eff (lispm-ui-effect
               var-sig
               (lambda (v)
                 ;; Witness that the variable binding itself already holds V when effect runs:
                 (push (cons v (default-value 'lispm-ui-test--watched-var)) observed)))))
    (unwind-protect
        (progn
          (should (eq var-sig supplied))
          (should (eq (lispm-ui-signal-get var-sig) 'alpha))
          (setq lispm-ui-test--watched-var 'beta)
          (should (eq (lispm-ui-signal-get var-sig) 'beta))
          (should (equal observed '((beta . beta))))
          ;; Dynamic `let' + inner `setq' restores signal on `unlet':
          (let ((lispm-ui-test--watched-var 'temp))
            (should (eq (lispm-ui-signal-get var-sig) 'temp))
            (setq lispm-ui-test--watched-var 'inner)
            (should (eq (lispm-ui-signal-get var-sig) 'inner)))
          (should (eq lispm-ui-test--watched-var 'beta))
          (should (eq (lispm-ui-signal-get var-sig) 'beta))
          ;; `set-default' in a buffer with a local binding does not clobber the local binding:
          (with-temp-buffer
            (setq-local lispm-ui-test--watched-var 'local-val)
            (setq-default lispm-ui-test--watched-var 'global-val)
            (should (eq lispm-ui-test--watched-var 'local-val))
            (should (eq (default-value 'lispm-ui-test--watched-var) 'global-val))
            (should (eq (lispm-ui-signal-get var-sig) 'global-val)))
          (lispm-ui-signal-unwatch-variable 'lispm-ui-test--watched-var)
          (setq lispm-ui-test--watched-var 'gamma)
          (should (eq (lispm-ui-signal-get var-sig) 'global-val)))
      (lispm-ui-effect-dispose eff)
      (lispm-ui-signal-unwatch-variable 'lispm-ui-test--watched-var)))
  ;; Look signal updates via `lispm-ui-look-set':
  (let ((saved-look lispm-ui-look))
    (unwind-protect
        (progn
          (lispm-ui-look-set 'win3)
          (should (eq lispm-ui-look 'win3))
          (should (eq (lispm-ui-signal-get lispm-ui-look-signal) 'win3)))
      (lispm-ui-look-set saved-look)))
  ;; Relational list derivation (filter + non-destructive sort + projection):
  (let* ((raw-list (list '(:id b :score 20) '(:id a :score 10) '(:id c :score 30)))
         (items-sig (lispm-ui-signal raw-list))
         (filter-sig (lispm-ui-signal 15))
         (sort-sig (lispm-ui-signal 'desc))
         (rows-sig (lispm-ui-list-derive
                    items-sig
                    :filter-signal filter-sig
                    :sort-signal sort-sig
                    :predicate (lambda (item min-score)
                                 (>= (plist-get item :score) min-score))
                    :comparator (lambda (x y dir)
                                  (if (eq dir 'desc)
                                      (> (plist-get x :score) (plist-get y :score))
                                    (< (plist-get x :score) (plist-get y :score))))
                    :projector (lambda (item) (plist-get item :id)))))
    (should (equal (lispm-ui-signal-get rows-sig) '(c b)))
    ;; Original caller list is never mutated in place:
    (should (equal (mapcar (lambda (x) (plist-get x :id)) raw-list) '(b a c)))
    (lispm-ui-frp-batch
      (lispm-ui-signal-set filter-sig nil)
      (lispm-ui-signal-set sort-sig 'asc))
    (should (equal (lispm-ui-signal-get rows-sig) '(a b c)))
    ;; Even when filter-sig is nil, sorting must not mutate raw-list:
    (should (equal (mapcar (lambda (x) (plist-get x :id)) raw-list) '(b a c)))))

(ert-deftest lispm-ui-test-frp-streams-and-combinators ()
  "Event streams support `map', `filter', `merge', `fold', and time-windowed
`buffer-within' accumulation."
  (let* ((s1 (lispm-ui-stream))
         (s2 (lispm-ui-stream))
         (merged (lispm-ui-stream-merge
                  (lispm-ui-stream-map (lambda (x) (* x 10))
                                       (lispm-ui-stream-filter #'cl-evenp s1))
                  s2))
         (sum-sig (lispm-ui-stream-fold #'+ 0 merged))
         (clock 100.0)
         (typed-stream (lispm-ui-stream))
         (typed-sig (lispm-ui-stream-buffer-within
                     1.0 (lambda (acc ch) (concat acc (char-to-string ch)))
                     "" typed-stream (lambda () clock))))
    (dolist (x '(1 2 3 4))
      (lispm-ui-stream-emit s1 x))
    (lispm-ui-stream-emit s2 5)
    (should (= (lispm-ui-signal-get sum-sig) 65))
    ;; Time-windowed type-select accumulation:
    (lispm-ui-stream-emit typed-stream ?a)
    (setq clock 100.4)
    (lispm-ui-stream-emit typed-stream ?d)
    (setq clock 100.8)
    (lispm-ui-stream-emit typed-stream ?a)
    (should (equal (lispm-ui-signal-get typed-sig) "ada"))
    ;; After > 1.0s pause, buffer resets:
    (setq clock 102.5)
    (lispm-ui-stream-emit typed-stream ?b)
    (should (equal (lispm-ui-signal-get typed-sig) "b"))))

(ert-deftest lispm-ui-test-frp-form-and-modal-step ()
  "Forms expose per-field reactive signals and derived all-values signals;
alert and hold modal state machines transition purely."
  (let ((buffer (lispm-ui-form "Reactive"
                               '((host :type text :label "Host" :value "localhost")
                                 (port :type text :label "Port" :value "8080")))))
    (unwind-protect
        (with-current-buffer buffer
          (let ((host-sig (lispm-ui-form-signal 'host))
                (seen nil))
            (should (lispm-ui-signal-p host-sig))
            (lispm-ui-effect lispm-ui-form--all-values-signal
                             (lambda (vals) (push (alist-get 'host vals) seen)))
            (lispm-ui-form-set 'host "lispm.org" 'port "9000")
            (should (equal (lispm-ui-signal-get host-sig) "lispm.org"))
            (should (equal seen '("lispm.org")))))
      (kill-buffer buffer)))
    ;; Pure alert step verification without popup frames:
  (let* ((buttons '(("Cancel" cancel cancel) ("OK" ok default)))
         (s0 (lispm-ui-alert--make-state))
         (s1 (car (lispm-ui-alert--step s0 'tab buttons 'ok 'cancel #'ignore)))
         (s2 (car (lispm-ui-alert--step s1 'tab buttons 'ok 'cancel #'ignore)))
         (act (cdr (lispm-ui-alert--step s2 ?\s buttons 'ok 'cancel #'ignore))))
    (should (eq (lispm-ui-alert--state-focused s1) 'cancel))
    (should (eq (lispm-ui-alert--state-focused s2) 'ok))
    (should (equal act '((:flash-press ok))))))

(ert-deftest lispm-ui-test-frp-codex-review-regressions ()
  "Regression tests for Codex review findings:
1. Macro hygiene of `lispm-ui-frp-batch' (no variable capture of `outer').
2. Mid-batch pull (`lispm-ui-signal-get') on a derived signal still runs effects at commit.
3. Aborted batch recovers graph state without orphaning dirty derived signals.
4. Form derived `all-values' signal normalizes password vs text fields across buffers.
5. Form `:on-change' batches initiating field change and dependent field updates."
  ;; 1. Macro hygiene (`outer' is not captured)
  (let ((outer 'caller-value))
    (should (eq (lispm-ui-frp-batch outer) 'caller-value)))
  ;; 1b. Re-entrant `signal-set' inside an effect maintains topological ordering
  (let* ((s1 (lispm-ui-signal 1))
         (s2 (lispm-ui-signal 10))
         (d2 (lispm-ui-signal-map (lambda (x) (* x 2)) s2))
         (trace nil))
    (lispm-ui-effect s1 (lambda (v)
                          (push (list 'eff1 v) trace)
                          (when (= v 2)
                            (lispm-ui-signal-set s2 20))))
    (lispm-ui-effect (list s1 d2)
                     (lambda (v1 v2)
                       (push (list 'eff2 v1 v2) trace)))
    (lispm-ui-signal-set s1 2)
    ;; When eff1 sets s2=20, d2 (40) is recomputed before eff2 runs!
    (should (equal (nreverse trace) '((eff1 2) (eff2 2 40)))))
  ;; 2. Mid-batch pull still triggers effects
  (let* ((src (lispm-ui-signal 1))
         (derived (lispm-ui-signal-map (lambda (x) (* x 10)) src))
         (seen nil))
    (lispm-ui-effect derived (lambda (v) (push v seen)))
    (lispm-ui-frp-batch
      (lispm-ui-signal-set src 2)
      (should (= (lispm-ui-signal-get derived) 20)))
    (should (equal seen '(20)))
    ;; 3. Aborted batch recovers graph state
    (ignore-errors
      (lispm-ui-frp-batch
        (lispm-ui-signal-set src 3)
        (error "Abort mid-batch")))
    (lispm-ui-signal-set src 4)
    (should (= (lispm-ui-signal-get derived) 40))
    (should (equal (car seen) 40)))
  ;; 4 & 5. Form cross-buffer normalization and batched `:on-change'
  (let ((buffer nil)
        (snapshots nil))
    (setq buffer
          (lispm-ui-form
           "CodexForm"
           (list (list 'user :type 'text :label "User" :value "alice"
                       :on-change (lambda (v)
                                    (lispm-ui-form-set 'mirror (upcase (or v "")))))
                 (list 'mirror :type 'text :label "Mirror" :value "ALICE")
                 (list 'secret :type 'password :label "Secret" :value "  keep-spaces  "))))
    (unwind-protect
        (progn
          (with-current-buffer buffer
            (lispm-ui-effect lispm-ui-form--all-values-signal
                             (lambda (vals) (push vals snapshots)))
            (lispm-ui-form--changed 'user "bob"))
          ;; `:on-change' updated `mirror' inside the same batch as `user':
          ;; only one committed snapshot should have been emitted, with both updated.
          (should (= (length snapshots) 1))
          (should (equal (alist-get 'user (car snapshots)) "bob"))
          (should (equal (alist-get 'mirror (car snapshots)) "BOB"))
          ;; Updating password inside a batch that commits outside the form buffer
          ;; still preserves leading/trailing spaces on the password field:
          (with-temp-buffer
            (lispm-ui-frp-batch
              (with-current-buffer buffer
                (lispm-ui-form--set-raw-value 'secret "  padded  "))))
          (should (equal (alist-get 'secret (car snapshots)) "  padded  ")))
      (when (buffer-live-p buffer)
        (kill-buffer buffer))))
  ;; 6. Derived signal stays stale if its compute function signals an error
  (let* ((denom (lispm-ui-signal 1))
         (quot (lispm-ui-signal-map (lambda (d) (/ 10 d)) denom)))
    (should (= (lispm-ui-signal-get quot) 10))
    (should-error (lispm-ui-signal-set denom 0))
    (should (lispm-ui-signal-stale quot))
    (should-error (lispm-ui-signal-get quot)))
  ;; 7. `lispm-ui-effect' validates all sources before attaching subscriptions
  (let ((valid-sig (lispm-ui-signal 1)))
    (should-error (lispm-ui-effect (list valid-sig 'not-a-signal) #'ignore)
                  :type 'lispm-ui-frp-error)
    (should-not (lispm-ui-signal-effects valid-sig)))
  ;; 8. `lispm-ui-modal-run' renders immediately even inside an outer `lispm-ui-frp-batch'
  (let ((events '(step done))
        (rendered nil))
    (cl-letf (((symbol-function 'lispm-ui-modal-read)
               (lambda () (pop events))))
      (lispm-ui-frp-batch
        (lispm-ui-modal-run
         :initial 0
         :step (lambda (st ev)
                 (if (eq ev 'step)
                     (cons (1+ st) nil)
                   (cons st (list (list :return st)))))
         :render (lambda (st) (push st rendered)))))
    (should (equal rendered '(1)))))

(ert-deftest lispm-ui-test-ask-string-passwd-number ()
  "Verify `lispm-ui-read-string', `lispm-ui-read-passwd', and `lispm-ui-read-number'."
  ;; 1. Modal prompt path via `lispm-ui-form-prompt-function':
  (let* ((calls nil)
         (lispm-ui-form-prompt-function
          (lambda (prompt &rest args)
            (push (cons prompt args) calls)
            (cond ((equal prompt "Port: ") "9090")
                  ((plist-get args :on-change)
                   (funcall (plist-get args :on-change) "live")
                   "final")
                  (t "secret"))))
         (live nil))
    (should (equal (lispm-ui-read-string "Query: " :initial "q"
                                         :on-change (lambda (v) (setq live v)))
                   "final"))
    (should (equal live "live"))
    (should (equal (lispm-ui-read-passwd "Token: " t) "secret"))
    (should (= (length calls) 3))
    (should (= (lispm-ui-read-number "Port: " 8080) 9090)))
  ;; 2. Minibuffer fallback path:
  (let ((lispm-ui-form-prompt-function nil)
        (lispm-ui-current-palette nil)
        (seen nil))
    (cl-letf (((symbol-function 'lispm-ui-popup-available-p) (lambda () nil))
              ((symbol-function 'read-string)
               (lambda (prompt &rest _) (push prompt seen) "plain"))
              ((symbol-function 'completing-read)
               (lambda (prompt &rest _) (push prompt seen) "picked"))
              ((symbol-function 'read-passwd)
               (lambda (prompt &rest _) (push prompt seen) "pw"))
              ((symbol-function 'read-number)
               (lambda (prompt &rest _) (push prompt seen) 42)))
      (should (equal (lispm-ui-read-string "Name: ") "plain"))
      (should (equal (lispm-ui-read-string "Model: " :choices '("a" "b") :default "a") "picked"))
      (should (equal (lispm-ui-read-passwd "Secret: ") "pw"))
      (should (= (lispm-ui-read-number "Count: " 1) 42))
      (should (= (length seen) 4)))))

(ert-deftest lispm-ui-test-form-modal-and-save-file ()
  "Verify `lispm-ui-form-modal', `lispm-ui-choose-directory', and `lispm-ui-save-file'."
  ;; 1. Multi-field `lispm-ui-form-modal' submit and cancel:
  (let ((lispm-ui-current-palette (lispm-ui-test--classic-palette))
        (opened-buffer nil)
        (action 'submit))
    (cl-letf (((symbol-function 'widget-image-find)
               (lambda (image) (and (eq (car-safe image) 'image) image)))
              (lispm-ui-form-modal-function nil)
              (lispm-ui-form-modal-show-function
               (lambda (buffer) (setq opened-buffer buffer) nil))
              ((symbol-function 'recursive-edit)
               (lambda ()
                 (with-current-buffer opened-buffer
                   (if (eq action 'submit)
                       (lispm-ui-form-submit)
                     (lispm-ui-form-cancel))))))
      (should (equal (lispm-ui-form-modal
                      "Login" '((user :type text :label "User" :value "ada")))
                     '((user . "ada"))))
      (setq action 'cancel)
      (should (eq (condition-case nil
                      (progn
                        (lispm-ui-form-modal
                         "Login" '((user :type text :label "User" :value "ada")))
                        nil)
                    (quit 'quitted))
                  'quitted))))
  ;; 2. `lispm-ui-form-prompt' forwards `:on-change' into `:value' field:
  (let ((lispm-ui-current-palette (lispm-ui-test--classic-palette))
        (opened-buffer nil)
        (observed nil))
    (cl-letf (((symbol-function 'widget-image-find)
               (lambda (image) (and (eq (car-safe image) 'image) image)))
              (lispm-ui-form-prompt-function nil)
              (lispm-ui-form-modal-show-function
               (lambda (buffer) (setq opened-buffer buffer) nil))
              ((symbol-function 'recursive-edit)
               (lambda ()
                 (with-current-buffer opened-buffer
                   (lispm-ui-form--changed :value "typed")
                   (lispm-ui-form-submit)))))
      (should (equal (lispm-ui-form-prompt
                      "Find:" :on-change (lambda (v) (push v observed)))
                     "typed"))
      (should (equal observed '("typed")))))
  ;; 3. `lispm-ui-choose-directory' and `lispm-ui-save-file':
  (let ((asked nil))
    (let ((lispm-ui-choose-file-function
           (lambda (&rest args) (setq asked args) "/tmp/")))
      (should (equal (lispm-ui-choose-directory :title "Folder" :directory "/tmp/") "/tmp/"))
      (should (eq (plist-get asked :predicate) #'file-directory-p)))
    (let ((lispm-ui-save-file-function
           (lambda (&rest args) (setq asked args) "/tmp/out.txt")))
      (should (equal (lispm-ui-save-file :title "Export" :directory "/tmp/" :name "out.txt")
                     "/tmp/out.txt"))
      (should (equal (plist-get asked :name) "out.txt")))
    (let ((lispm-ui-save-file-function nil))
      (cl-letf (((symbol-function 'read-file-name)
                 (lambda (_prompt dir _def _mustmatch init)
                   (expand-file-name init dir))))
        (should (equal (lispm-ui-save-file :directory "/tmp/" :name "note.txt")
                       (expand-file-name "note.txt" "/tmp/")))))))

(ert-deftest lispm-ui-test-choose-default-grouped-search ()
  "Verify `lispm-ui-choose-default' groups >30 choices and supports Search…."
  (let ((choices (mapcar (lambda (i) (cons i (format "Item %02d" i)))
                         (number-sequence 1 35)))
        (lispm-ui-current-palette (lispm-ui-test--classic-palette))
        (seen-items nil)
        (menu-answers (list (list :label "Search…" :value :lispm-ui-choose-search)))
        (lispm-ui-form-prompt-function (lambda (&rest _) "item 24")))
    (cl-letf (((symbol-function 'lispm-ui-popup-available-p) (lambda () t))
              ((symbol-function 'lispm-ui-menu-choose)
               (lambda (items &rest _)
                 (push items seen-items)
                 (pop menu-answers))))
      (should (equal (lispm-ui-choose-default choices nil nil "Pick:") '(24)))
      (let ((top-items (car seen-items)))
        (should (equal (plist-get (car top-items) :label) "Search…"))
        (should (eq (nth 1 top-items) 'separator))
        (should (= (length (nthcdr 2 top-items)) 2))
        (should (= (length (plist-get (nth 2 top-items) :submenu)) 20))
        (should (= (length (plist-get (nth 3 top-items) :submenu)) 15))))))

(ert-deftest lispm-ui-test-form-select-paste-replace ()
  "Selecting and pasting into a form field replaces its text and leaves point
at the end for editing, even when `delete-selection-mode' is nil."
  (let* ((lispm-ui-current-palette nil)
         (transient-mark-mode t)
         (delete-selection-mode nil)
         (paste-text "grok-5.5")
         (paste-sym 'lispm-ui-test--paste-stub)
         (buffer (lispm-ui-form "Model Setup"
                                '((model :type text :label "Model" :value "gpt-6-sol")
                                  (secret :type password :label "The key" :value "old-secret")))))
    (defalias paste-sym (lambda () (interactive) (insert-for-yank paste-text)))
    (put paste-sym 'delete-selection (lambda () 'yank))
    (unwind-protect
        (save-window-excursion
          (switch-to-buffer buffer)
          (keymap-local-set "M-v" paste-sym)
          (let* ((model (alist-get 'model lispm-ui-form--widgets))
                 (start (widget-field-start model)))
            ;; M-a selects full field text rather than running backward-sentence.
            (goto-char start)
            (execute-kbd-macro (kbd "M-a"))
            (should (region-active-p))
            (should (= (region-beginning) start))
            (should (= (region-end) (+ start (length "gpt-6-sol"))))
            ;; Pasting via C-y replaces selection cleanly and places point at end.
            (kill-new "grok-5.5")
            (execute-kbd-macro (kbd "C-y"))
            (should (equal (lispm-ui-form-value 'model) "grok-5.5"))
            (should (= (point) (widget-field-text-end model)))
            ;; Deleting character-by-character removes newly pasted characters, leaving nothing of old value.
            (execute-kbd-macro (kbd "DEL DEL"))
            (should (equal (lispm-ui-form-value 'model) "grok-5"))
            (should (= (point) (widget-field-text-end model)))
            ;; Double-click select + M-v paste replaces full field value.
            (lispm-ui-test--form-mouse 'double-mouse-1 (1+ start))
            (should (region-active-p))
            (setq paste-text "gpt-5.4")
            (execute-kbd-macro (kbd "M-v"))
            (should (equal (lispm-ui-form-value 'model) "gpt-5.4"))
            (should (= (point) (widget-field-text-end model)))
            (execute-kbd-macro (kbd "DEL"))
            (should (equal (lispm-ui-form-value 'model) "gpt-5."))
            ;; Mouse drag starting in padding to before field start clamps selection inside editable bounds.
            (let ((pad (+ start 20)))
              (lispm-ui-test--form-mouse 'drag-mouse-1 pad (max (point-min) (- start 4)))
              (should (region-active-p))
              (should (= (region-beginning) start))
              (should (= (region-end) (widget-field-text-end model)))
              (setq paste-text (propertize "grok-5.5" 'face 'bold 'lispm-ui-form-padding t))
              (execute-kbd-macro (kbd "M-v"))
              (should (equal (lispm-ui-form-value 'model) "grok-5.5"))
              (should-not (get-text-property start 'face))
              (should-not (get-text-property start 'lispm-ui-form-padding)))
            ;; Selecting and typing replaces instead of prepending.
            (execute-kbd-macro (kbd "M-a"))
            (execute-kbd-macro (kbd "x"))
            (should (equal (lispm-ui-form-value 'model) "x"))
            ;; Password field replacement preserves masking and replaces value cleanly.
            (let* ((secret (alist-get 'secret lispm-ui-form--widgets))
                   (sec-start (widget-field-start secret)))
              (goto-char sec-start)
              (execute-kbd-macro (kbd "M-a"))
              (kill-new "new-secret")
              (execute-kbd-macro (kbd "C-y"))
              (should (equal (lispm-ui-form-value 'secret) "new-secret"))
              (should (equal (lispm-ui-test--form-text 'secret) (make-string 10 ?*)))
              (execute-kbd-macro (kbd "DEL DEL"))
              (should (equal (lispm-ui-form-value 'secret) "new-secr")))))
      (fmakunbound paste-sym)
      (setplist paste-sym nil)
      (kill-buffer buffer))))

(ert-deftest lispm-ui-test-phase0-modal-look-and-controls ()
  "Verify Phase 0 modal ESC/Meta, look cache watcher, and disabled button fixes."
  ;; 1. Modal keymap preserves M-a while binding <escape>, ESC ESC, and quit:
  (let ((buf (lispm-ui-form "Modal" '((name :type text :label "Name" :value "hi")))))
    (unwind-protect
        (with-current-buffer buf
          (lispm-ui-form--setup-modal-keymap)
          (should (eq (key-binding (kbd "M-a")) #'lispm-ui-form-select-field))
          (should (eq (lookup-key (current-local-map) [remap keyboard-quit]) #'lispm-ui-form-cancel))
          (should (eq (lookup-key (current-local-map) (kbd "<escape>")) #'lispm-ui-form-escape))
          (should (eq (lookup-key (current-local-map) (kbd "ESC ESC")) #'lispm-ui-form-cancel)))
      (kill-buffer buf)))
  ;; 2. `lispm-ui-look' variable watcher keeps `lispm-ui-look-signal' synced,
  ;;    `lispm-ui-look-define' copies properties non-destructively, and
  ;;    `lispm-ui-look-image' isolates images across looks:
  (let ((saved-look lispm-ui-look)
        (props (list :title "Temp" :family 'classic))
        (lispm-ui--images (make-hash-table :test #'equal))
        (lispm-ui-current-palette (lispm-ui-test--classic-palette))
        (drawn 0))
    (unwind-protect
        (progn
          (lispm-ui-look-define 'phase0-temp (car props) (cadr props) (caddr props) (cadddr props))
          (plist-put props :title "Mutated")
          (should (equal (lispm-ui-look-get :title 'phase0-temp) "Temp"))
          (setq lispm-ui-look 'phase0-temp)
          (should (eq (lispm-ui-signal-get lispm-ui-look-signal) 'phase0-temp))
          (cl-letf (((symbol-function 'lispm-ui-svg-image) (lambda (svg &rest _) svg)))
            (let ((a (lispm-ui-look-image '(p0-test) (lambda () (cl-incf drawn) (svg-create 4 4))))
                  (_ (setq lispm-ui-look 'classic))
                  (b (lispm-ui-look-image '(p0-test) (lambda () (cl-incf drawn) (svg-create 4 4)))))
              (should-not (eq a b))
              (should (= drawn 2)))))
      (setq lispm-ui-looks (assq-delete-all 'phase0-temp lispm-ui-looks))
      (setq lispm-ui-look saved-look)))
  ;; 3. Disabled default push button preserves `:default' and omits `action':
  (let ((lispm-ui-current-palette (lispm-ui-test--classic-palette))
        seen)
    (cl-letf (((symbol-function 'lispm-ui-push-button)
               (lambda (label &rest args)
                 (push (cons label args) seen)
                 (propertize " " 'display `(image :type svg :data ,label)))))
      (with-temp-buffer
        (lispm-ui-insert-push-button "Save" #'ignore :default t :disabled t)
        (should (equal (car seen) '("Save" :default t :state disabled)))
        (should-not (button-at (point-min)))))))

(ert-deftest lispm-ui-test-phase0-form-regressions ()
  "Verify Phase 0 form validation, password copy, text-area, SPC, and status redraw."
  ;; 1. `:validate' runs once per submit; status `:on-change' redraws in place:
  (let* ((val-calls 0)
         (status-key-widget nil)
         (buf (lispm-ui-form
               "Form"
               `((name :type text :label "Name" :value "ada"
                       :validate ,(lambda (_) (cl-incf val-calls) "bad")
                       :on-change ,(lambda (v) (lispm-ui-form-set 'note (concat "v=" v))))
                 (flag :type check :text "Check")
                 (note :type status :value "init")
                 (area :type text :label "Notes" :lines 3 :value "one\ntwo")
                 (pw :type password :label "Secret" :value "topsecret")))))
    (unwind-protect
        (with-current-buffer buf
          (should-error (lispm-ui-form-submit) :type 'user-error)
          (should (= val-calls 1))
          (setq status-key-widget (alist-get 'name lispm-ui-form--widgets))
          (lispm-ui-form--changed 'name "grace")
          (should (memq 'note lispm-ui-form--stale-status))
          (lispm-ui-form--flush-deferred nil)
          (should-not lispm-ui-form--stale-status)
          (should (eq (alist-get 'name lispm-ui-form--widgets) status-key-widget))
          (should (string-match-p "v=grace" (buffer-string)))
          ;; `C-x h' inside multi-line `area' excludes trailing synthetic newlines:
          (let* ((aw (alist-get 'area lispm-ui-form--widgets))
                 (astart (widget-field-start aw)))
            (goto-char astart)
            (lispm-ui-form-select-all)
            (should (equal (buffer-substring-no-properties (region-beginning) (region-end))
                           "one\ntwo")))
          ;; `SPC' on focused checkbox toggles value:
          (let* ((fw (alist-get 'flag lispm-ui-form--widgets))
                 (fstart (overlay-start (widget-get fw :button-overlay))))
            (goto-char fstart)
            (lispm-ui-form-activate-or-space)
            (should (lispm-ui-form-value 'flag)))
          ;; Copying masked password strips `'secret' text:
          (let* ((pw (alist-get 'pw lispm-ui-form--widgets))
                 (copied (filter-buffer-substring (widget-field-start pw)
                                                  (widget-field-text-end pw))))
            (should-not (string-match-p "topsecret" copied))))
      (kill-buffer buf)))
  ;; 2. Ask validation emits clean single-prefix messages:
  (let ((lispm-ui-current-palette (lispm-ui-test--classic-palette))
        (seen-validate nil))
    (cl-letf (((symbol-function 'lispm-ui-popup-available-p) (lambda () t))
              ((symbol-function 'lispm-ui-form-prompt)
               (lambda (_p &rest args)
                 (setq seen-validate (plist-get args :validate))
                 (or (plist-get args :initial) "42"))))
      (should (equal (lispm-ui-read-passwd "PIN:" t) "42"))
      (should (equal (funcall seen-validate "wrong") "Passwords do not match"))
      (should (= (lispm-ui-read-number "Port:") 42))
      (should (equal (funcall seen-validate "nan") "Enter a valid number"))
      (let ((chosen (lispm-ui--prompt-project-directory "Dir:" nil nil)))
        (should (stringp chosen))
        (should (equal (funcall seen-validate "/nonexistent-phase0-path-xyz")
                       "Choose an existing folder"))))))

(ert-deftest lispm-ui-test-phase0-frp-scope-list-and-helpers ()
  "Verify Phase 0 FRP scope/cycle/batch fixes, list/dialog updates, and new public APIs."
  ;; 1. `lispm-ui-frp-batch' drops error flush and recovers stale derived signals:
  (let* ((src (lispm-ui-signal 1))
         (der (lispm-ui-signal-derived (list src) (lambda (n) (* n 10))))
         (bad nil))
    (should (= (lispm-ui-signal-get der) 10))
    (should-error
     (lispm-ui-frp-batch
       (lispm-ui-signal-set src 2)
       (when (zerop (lispm-ui-signal-get der)) (setq bad t))
       (error "Abort batch")))
    (should (= lispm-ui-frp--batch-depth 0))
    (lispm-ui-signal-set src 3)
    (should (= (lispm-ui-signal-get der) 30)))
  ;; 2. Cycle guard triggers `lispm-ui-frp-error':
  (let* ((lispm-ui-frp-max-flush-steps 5)
         (a (lispm-ui-signal 0))
         (eff (lispm-ui-effect a (lambda (n) (lispm-ui-signal-set a (1+ n))))))
    (unwind-protect
        (should-error (lispm-ui-signal-set a 1) :type 'lispm-ui-frp-error)
      (lispm-ui-effect-dispose eff)))
  ;; 3. `lispm-ui-scope' disposes effects and combinators on kill-buffer:
  (let* ((raw (lispm-ui-stream))
         (sig (lispm-ui-signal "a"))
         (hits 0)
         (buf (generate-new-buffer " *p0-scope*"))
         (scope (lispm-ui-scope-attach-buffer (lispm-ui-scope-create) buf)))
    (lispm-ui-with-scope scope
      (let* ((mapped (lispm-ui-stream-map #'upcase raw))
             (folded (lispm-ui-stream-fold #'concat "" mapped)))
        (lispm-ui-effect (list sig folded) (lambda (_s _f) (cl-incf hits)) t)
        (lispm-ui-stream-emit raw "x")
        (should (= hits 2))
        (should (equal (lispm-ui-signal-get folded) "X"))))
    (kill-buffer buf)
    (lispm-ui-stream-emit raw "y")
    (should (= hits 2)))
  ;; 4. List derive `:filter-when`, `list-header`, and public helpers:
  (let* ((items (lispm-ui-signal '("alpha" "beta" "apricot")))
         (filt (lispm-ui-signal "all"))
         (der (lispm-ui-list-derive items :filter-signal filt
                                     :filter-when (lambda (f) (and f (not (equal f "all"))))
                                     :predicate (lambda (x f) (string-prefix-p f x))))
         (palette (lispm-ui-test--classic-palette))
         (lispm-ui-current-palette palette))
    (should (equal (lispm-ui-signal-get der) '("alpha" "beta" "apricot")))
    (lispm-ui-signal-set filt "a")
    (should (equal (lispm-ui-signal-get der) '("alpha" "apricot")))
    (cl-letf (((symbol-function 'lispm-ui-tty-p) (lambda (&optional _) t)))
      (should (string-match-p "↑" (lispm-ui-list-header '(("Name" 80 t)) nil t)))
      (should (string-match-p "↓" (lispm-ui-list-header '(("Name" 80 t)) nil nil))))
    (should (equal (lispm-ui-color-hex "#abc") "#aabbcc"))
    (should (equal (lispm-ui-without-gui-action lispm-ui-in-gui-action) nil))
    (cl-letf (((symbol-function 'lispm-ui-text-width) (lambda (s &optional _) (* 8 (length s)))))
      (should (equal (lispm-ui-text-wrap-pixels "hi\nthere friend" 56) '("hi" "there" "friend"))))
    (should (eq (car-safe (lispm-ui-image-well nil 32 32)) 'image))
    (should (fboundp 'lispm-ui-menu-rows))
    (should (fboundp 'lispm-ui-menu-width))
    (should (fboundp 'lispm-ui-menu-item-enabled-p)))
  ;; 5. `directory-only` file dialog chooses current folder via `M-return` or `C-@`:
  (lispm-ui-test--with-pictures
    (lispm-ui-test--with-file-dialog-keys
      (let ((unread-command-events '(M-return)))
        (should (equal (lispm-ui-file-dialog :directory folder :predicate #'file-directory-p)
                       (file-name-as-directory (expand-file-name folder)))))
      (let ((unread-command-events '(?\C-@ return)))
        (should (equal (lispm-ui-file-dialog :directory folder :predicate #'file-directory-p)
                       (file-name-as-directory (expand-file-name folder))))))))

;;;; Usability audit regressions (v0.14.2)

(ert-deftest lispm-ui-test-completing-read-over-60-delegates ()
  "Candidate sets larger than 60 delegate to `orig-fn' rather than opening a
blind form prompt with `:choices nil', while empty optional completion
still opens `lispm-ui-form-prompt'."
  (let ((many (mapcar (lambda (i) (format "cand-%03d" i)) (number-sequence 1 75)))
        (orig-calls nil)
        (form-calls nil))
    (cl-letf (((symbol-function 'lispm-ui-gui-action-p) (lambda () t))
              ((symbol-function 'lispm-ui-popup-available-p) (lambda () t))
              ((symbol-function 'lispm-ui-form-prompt)
               (lambda (prompt &rest args)
                 (push (cons prompt args) form-calls)
                 "from-form")))
      (let ((orig (lambda (prompt collection &rest rest)
                    (push (list prompt (length collection) rest) orig-calls)
                    "from-orig")))
        (should (equal (lispm-ui--intercept-completing-read
                        orig "Pick: " many nil t)
                       "from-orig"))
        (should (= (length orig-calls) 1))
        (should-not form-calls)
        (should (equal (lispm-ui--intercept-completing-read
                        orig "Pick optional: " many nil nil)
                       "from-orig"))
        (should (= (length orig-calls) 2))
        (should-not form-calls)
        (should (equal (lispm-ui--intercept-completing-read
                        orig "Free input: " nil nil nil)
                       "from-form"))
        (should (= (length form-calls) 1))
        (should (equal (lispm-ui--intercept-completing-read
                        orig "Dynamic required: " nil nil t)
                       "from-orig"))
        (should (= (length orig-calls) 3))))))

(ert-deftest lispm-ui-test-form-modified-and-escape ()
  "Verify `lispm-ui-form-modified-p', Evil insert escape, modified discard
confirmation, unmodified immediate cancel, and nested recursion guard."
  (let* ((cancelled 0)
         (confirmed-prompts nil)
         (confirm-answer nil)
         (normal-called 0)
         (buf (lispm-ui-form "Edit"
                             '((name :type text :label "Name" :value "ada")
                               (note :type status :value "ready"))
                             :on-cancel (lambda () (cl-incf cancelled)))))
    (unwind-protect
        (with-current-buffer buf
          (should-not (lispm-ui-form-modified-p))
          ;; Updating a non-editable status field does not mark form modified:
          (lispm-ui-form-set 'note "updated")
          (should-not (lispm-ui-form-modified-p))
          ;; Evil insert state transitions to normal state without cancelling:
          (setq-local evil-local-mode t
                      evil-state 'insert)
          (cl-letf (((symbol-function 'evil-normal-state)
                     (lambda (&optional _)
                       (cl-incf normal-called)
                       (setq-local evil-state 'normal))))
            (lispm-ui-form-escape)
            (should (= normal-called 1))
            (should (eq evil-state 'normal))
            (should (= cancelled 0))
            (should (buffer-live-p buf)))
          (setq-local evil-local-mode nil)
          ;; Modifying an editable field marks the form modified:
          (lispm-ui-form-set 'name "grace")
          (should (lispm-ui-form-modified-p))
          (cl-letf (((symbol-function 'lispm-ui-confirm)
                     (lambda (q &rest _)
                       (push q confirmed-prompts)
                       confirm-answer)))
            (let ((noninteractive nil))
              ;; Declining confirmation preserves the form:
              (setq confirm-answer nil)
              (lispm-ui-form-escape)
              (should (= (length confirmed-prompts) 1))
              (should (= cancelled 0))
              (should (buffer-live-p buf))
              ;; Restoring initial value clears modified state; escape cancels without prompt:
              (lispm-ui-form-set 'name "ada")
              (should-not (lispm-ui-form-modified-p))
              ;; Re-modify and confirm discard -> cancels:
              (lispm-ui-form-set 'name " hopper ")
              (should (lispm-ui-form-modified-p))
              (setq confirm-answer t)
              (lispm-ui-form-escape)
              (should (= (length confirmed-prompts) 2))
              (should (= cancelled 1)))))
      (when (buffer-live-p buf)
        (kill-buffer buf))))
  ;; Unmodified form cancels immediately without prompting in interactive mode:
  (let* ((cancelled 0)
         (prompted nil)
         (buf (lispm-ui-form "Clean"
                             '((name :type text :label "Name" :value "ada"))
                             :on-cancel (lambda () (cl-incf cancelled)))))
    (unwind-protect
        (with-current-buffer buf
          (cl-letf (((symbol-function 'lispm-ui-confirm)
                     (lambda (&rest _) (setq prompted t) t)))
            (let ((noninteractive nil))
              (lispm-ui-form-escape)
              (should-not prompted)
              (should (= cancelled 1)))))
      (when (buffer-live-p buf)
        (kill-buffer buf))))
  ;; Nested recursion-depth guard signals user-error instead of swallowing:
  (let ((done nil)
        (exiter (lispm-ui-form--make-modal-exiter 0 (lambda (ok val) (setq done (cons ok val))))))
    (cl-letf (((symbol-function 'recursion-depth) (lambda () 2)))
      (should-error (funcall exiter t '((a . "1"))) :type 'user-error)
      (should-not done))))

(ert-deftest lispm-ui-test-file-dialog-clipboard-and-path ()
  "Verify `lispm-ui-file-dialog' navigates to pasted file/folder paths and
go-to-path input."
  (lispm-ui-test--with-pictures
    (let ((sub (expand-file-name "albums" folder))
          (cover (expand-file-name "albums/cover.png" folder)))
      (lispm-ui-test--with-file-dialog-keys
        ;; C-y pastes a file path, navigates to its parent folder, and selects it:
        (let ((kill-ring nil))
          (kill-new cover)
          (let ((unread-command-events '(?\C-y return)))
            (should (equal (lispm-ui-file-dialog :directory folder :predicate picture-p)
                           cover))))
        ;; M-v pastes a directory path when not already there, then Return selects first item:
        (let ((kill-ring nil))
          (kill-new sub)
          (let ((unread-command-events '(?\M-v return)))
            (should (equal (lispm-ui-file-dialog :directory folder :predicate picture-p)
                           cover))))
        ;; `/' prompts for path via `read-file-name' and navigates cleanly:
        (cl-letf (((symbol-function 'read-file-name)
                   (lambda (_prompt dir &rest _)
                     (should (equal dir "/"))
                     cover)))
          (let ((unread-command-events '(?/ return)))
            (should (equal (lispm-ui-file-dialog :directory folder :predicate picture-p)
                           cover))))))))

(ert-deftest lispm-ui-test-tty-p-svg-guard ()
  "Verify `lispm-ui-tty-p' returns t in interactive graphic Emacs lacking SVG,
nil when SVG is available, and nil in batch mode regardless of SVG."
  ;; Batch mode always returns nil even when `display-graphic-p' is t and SVG is missing:
  (let ((noninteractive t))
    (cl-letf (((symbol-function 'display-graphic-p) (lambda (&optional _) t))
              ((symbol-function 'image-type-available-p) (lambda (_type) nil)))
      (should-not (lispm-ui-tty-p))))
  ;; Interactive graphic Emacs without `librsvg' falls back to text rendering:
  (let ((noninteractive nil))
    (cl-letf (((symbol-function 'display-graphic-p) (lambda (&optional _) t))
              ((symbol-function 'image-type-available-p) (lambda (_type) nil)))
      (should (lispm-ui-tty-p))
      (let ((lispm-ui-current-palette (lispm-ui-test--classic-palette)))
        (should-not (lispm-ui-popup-graphic-p))))
    ;; Interactive graphic Emacs WITH `librsvg' uses graphic rendering:
    (cl-letf (((symbol-function 'display-graphic-p) (lambda (&optional _) t))
              ((symbol-function 'image-type-available-p) (lambda (type) (eq type 'svg))))
      (should-not (lispm-ui-tty-p)))
    ;; Interactive TTY Emacs returns t:
    (cl-letf (((symbol-function 'display-graphic-p) (lambda (&optional _) nil))
              ((symbol-function 'image-type-available-p) (lambda (_type) t)))
      (should (lispm-ui-tty-p)))))

(defvar corfu-mode nil)
(defvar corfu-auto t)

(ert-deftest lispm-ui-test-form-disables-completion-popups-and-focuses-submit ()
  "Verify `lispm-ui-form-mode' suppresses `corfu-mode' (even when turned on
from `after-change-major-mode-hook' by `global-corfu-mode') and clears
`completion-at-point-functions', and `lispm-ui-form-focus-submit' places
point on the default submit button."
  (let* ((corfu-mode nil)
         (corfu-auto t)
         (completion-at-point-functions (list #'ignore))
         (submitted nil)
         (global-on (lambda ()
                      (setq-local corfu-mode t))))
    (add-hook 'after-change-major-mode-hook global-on)
    (unwind-protect
        (cl-letf (((symbol-function 'corfu-mode)
                   (lambda (&optional arg)
                     (setq-local corfu-mode (not (and (numberp arg) (< arg 0)))))))
          (let ((buf (lispm-ui-form
                      "Choose Project"
                      '((project :type choice :label "Project"
                                 :value "~/agents/"
                                 :choices (("~/agents/" . "agents (~/agents/)"))))
                      :on-submit (lambda (vals) (setq submitted vals)))))
            (unwind-protect
                (with-current-buffer buf
                  (should-not corfu-mode)
                  (should-not corfu-auto)
                  (should-not completion-at-point-functions)
                  (lispm-ui-form-focus-submit)
                  (widget-button-press (point))
                  (should (equal submitted '((project . "~/agents/")))))
              (when (buffer-live-p buf)
                (kill-buffer buf)))))
      (remove-hook 'after-change-major-mode-hook global-on))))

(ert-deftest lispm-ui-test-file-dialog-directory-only-selection-and-go-to-folder ()
  "In directory-only mode, Up above row 0 deselects to target the current
folder, jumping to a folder via `/' or paste leaves no child subfolder
selected so Return chooses that folder itself, and Shortcuts offers Go to Folder."
  (lispm-ui-test--with-pictures
    (let ((sub (file-name-as-directory (expand-file-name "albums" folder)))
          (root (file-name-as-directory (expand-file-name folder))))
      (make-directory (expand-file-name "nested" sub) t)
      (lispm-ui-test--with-file-dialog-keys
        ;; Up above row 0 deselects `albums' so Return chooses `folder' itself;
        ;; Down re-selects `albums'.
        (let ((unread-command-events '(?\C-p return)))
          (should (equal (lispm-ui-file-dialog :directory folder :predicate #'file-directory-p)
                         root)))
        (let ((unread-command-events '(?\C-p ?\C-n return)))
          (should (equal (lispm-ui-file-dialog :directory folder :predicate #'file-directory-p)
                         sub)))
        ;; `/' jumps to `sub' (which itself contains `nested') and Return chooses `sub' itself.
        (cl-letf (((symbol-function 'read-file-name)
                   (lambda (_prompt dir &rest _)
                     (should (equal dir "/"))
                     sub)))
          (let ((unread-command-events '(?/ return)))
            (should (equal (lispm-ui-file-dialog :directory folder :predicate #'file-directory-p)
                           sub))))
        ;; Pasting `sub' in directory-only mode also targets `sub' itself on Return.
        (let ((kill-ring nil))
          (kill-new sub)
          (let ((unread-command-events '(?\C-y return)))
            (should (equal (lispm-ui-file-dialog :directory folder :predicate #'file-directory-p)
                           sub))))
        ;; Shortcuts menu includes Go to Folder with `/' key hint.
        (let ((items (lispm-ui-file-dialog--place-items)))
          (should (seq-some (lambda (it)
                              (and (listp it)
                                   (eq (plist-get it :value) 'prompt)
                                   (equal (plist-get it :key) "/")))
                            items)))))))

(provide 'lispm-ui-test)
;;; lispm-ui-test.el ends here
