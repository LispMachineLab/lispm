;;;; SPDX-License-Identifier: AGPL-3.0-or-later
;;;; Copyright (C) 2026 Ryan.K.
;;;; desktop/lisp/lispm-desktop-surface.el --items, --icon-label, --draw-icon,
;;;; --step, --arrange-items, --menu and lispm-desktop-platinum-menubar.el.
(in-package :lispm.native)
(use-package :lispm.appkit)
(defvar *gen1* (equal (sb-ext:posix-getenv "LISPM_GEN1") "1"))
(defvar *launch* nil)
(defvar *essential* '("Finder" "Application Manager" "Control Panels" "Task Manager" "System Information" "System Console" "TextEdit" "Calculator" "Stickies" "Clock" "Character Map" "Help Viewer"))
(defvar *items* '((:home :label "Home") (:trash :label "Trash" :bottom t)))
(defvar *places* nil)
(defvar *selection* nil)
(defvar *menu* nil)
(defvar *highlight* nil)
(defvar *menu-held* nil)
(defvar *tree* nil)
(defvar *drag* nil)
(defvar *width* 0)
(defvar *height* 0)
(defvar *quit* nil)
;; lispm-desktop--picture. File access is limited to the startup grant.
(defvar *picture* (sb-ext:posix-getenv "LISPM_NATIVE_PICTURE"))
(defvar *position* (sb-ext:posix-getenv "LISPM_NATIVE_POSITION"))
(defvar *workspace* 1)
(defvar *count* 1)
;; Stable IDs survive menu renumbering. Keep only one live placement list.
(defvar *spaces* (list (list 1)))
(defvar *next-id* 2)
(defun current-space () (nth (1- *workspace*) *spaces*))
(defun switch-space (index)
  (setf (cdr (current-space)) *places*
        *workspace* index *places* (cdr (current-space)) *selection* nil))
(defun new-space ()
  (when (< *count* 8)
    (setf *spaces* (append *spaces* (list (list *next-id*))))
    (incf *next-id*)
    (switch-space (incf *count*))))
(defun close-space ()
  (when (> *count* 1)
    (setf *spaces* (remove (current-space) *spaces*)
          *workspace* (min *workspace* (decf *count*))
          *places* (cdr (current-space)) *selection* nil)))
(defvar *alert* nil)
(defvar *alert-held* nil)
;; One highlighted command at a time, using the desktop Platinum workspace menu.
(defun workspace-items ()
  (append (loop for i from 1 to *count* collect
            (list :label (format nil "Workspace ~d" i) :action :select
                  :index i :checked (= i *workspace*)))
          (list :separator
                (list :label "New Workspace" :action :new :enabled (< *count* 8))
                (list :label "Close Workspace" :action :close :enabled (> *count* 1)))))
(defun alert-node (s)
  ;; Single default button case of lispm-ui-alert--layout-at.
  (let* ((w (min 350 (- *width* 12))) (x (floor (- *width* w) 2))
         (y (max 20 (floor (- *height* 116) 2)))
         (bx (+ x w -83)) (by (+ y 76)))
    (format s "<rect data-surface='dialog' x='~d' y='~d' width='~d' height='116' fill='#dddddd'/>" x y w)
    (edges s x y w 116 '(0 #xffffff) '(0 #x777777))
    (label s *alert* (+ x 14) (+ y 31) 0 "start")
    (label s "LispM Native Foundation" (+ x 14) (+ y 53) 0 "start")
    (write-string (bevel bx by 68 24 (if *alert-held* :pressed :normal)) s)
    (label s "OK" (+ bx 34) (+ by 16) 0)
    (make-node :x x :y y :width w :height 116 :value :modal
      :children (list (make-node :x bx :y by :width 68 :height 24 :value :ok)))))
(defun icon (s entry)
  (destructuring-bind ((id &key label bottom) x y) entry
    (declare (ignore bottom))
    (let ((lit (eq id *selection*)) (width (if (eq id :home) 38 36)))
      (incf y 20)
      (loop for (a b w h c) in (ecase id (:home *home*) (:trash *trash*)) do
        (paint s (+ x 24 a) (+ y b) w h
               (if lit (ash (logand c #xfefefe) -1) c)))
      (paint s (- (+ x 40) (truncate width 2)) (+ y 36) width 16 (if lit 0 #xffffff))
      (label s label (+ x 40) (+ y 48) (if lit #xffffff 0) "middle" 12 width)
      (make-node :x x :y y :width 80 :height (cell-height) :value (list :icon id x y)))))
 ;; lispm-desktop-strip.el and platinum-controls.el --strip-tab
(defvar *collapsed* nil)
(defvar *strip-held* nil)
(defun clock-label ()
  (multiple-value-bind (sec minute hour) (get-decoded-time)
    (declare (ignore sec))
    (format nil "~2,'0d:~2,'0d" hour minute)))
(defun strip (s)
  (let ((top (- *height* 24)) (edge (if *collapsed* 0 104)))
    (unless *collapsed*
      (paint s 0 top edge 24 #xcccccc)
      (edges s 0 top edge 24 '(0 #xffffff) '(0 #x555555))
      (edges s 23 top 81 24 '(0 #xffffff) '(0 #x555555))
      (label s "–" 12 (+ top 16) 0)
      (label s (clock-label) 64 (+ top 16) 0))
    (loop for row in '("#########........"
      "#fffffff##......."
      "#fwwwwwww##......"
      "#fwfffffff##....."
      "#fwwfffffff##...."
      "#fwfgfffffff##..."
      "#fwfffwffffff##.."
      "#fwffffgff##ff##."
      "#fwwffffff#w#ff##"
      "#fwfgfffff#ww#f8#"
      "#fwfffwfff#ww#f8#"
      "#fwffffgff#ww#f8#"
      "#fwwffffff#ww#f8#"
      "#fwfgfffff#ww#f8#"
      "#fwfffwfff#ww#f8#"
      "#fwffffgff#w#ff##"
      "#fwwffffff##ff##."
      "#fwfgffffffff##.."
      "#fwfffffffff##..."
      "#fwffffffff##...."
      "#fwfffffff##....."
      "#f8888888##......"
      "#8444444##......."
      "#########........") for y from top do
      (loop for x = 0 then end
            for c = (when (< x (length row)) (char row x))
            for end = (and c (or (position c row :start (1+ x) :test-not #'char=) (length row))) while c
            do (paint s (+ edge x) y (- end x) 1
                      (case c (#\# 0) (#\f #xcccccc) (#\w #xffffff)
                              (#\g #x555555) (#\8 #x888888) (#\4 #x444444)))))
    (make-node :x 0 :y top :width (+ edge 17) :height 24 :value '(:strip))))
(defun bar (s)
  (paint s 0 0 *width* 20 #xdddddd)
  (paint s 0 0 *width* 1 #xffffff)
  (paint s 0 18 *width* 1 #x999999)
  (paint s 0 19 *width* 1 0)
  (paint s 0 8 1 10 #xffffff)
  (loop for row in '("#####5ADW" "###5AWWW" "##5DW" "#5DW" "#AW" "5W" "AW" "DW")
        for y from 0 do
    (loop for c across row for x from 0
          for color = (case c (#\# 0) (#\5 #x555555) (#\A #xaaaaaa) (#\D #xdddddd) (#\W #xffffff))
          do (paint s x y 1 1 color)
             (unless (char= c #\W) (paint s (- *width* x 1) y 1 1 color))))
  (loop for (key name x w) in (append '((:system "λ" 0 34) (:view "View" 34 50) (:special "Special" 84 68))
                         (list (list :workspace (format nil "Workspace ~d" *workspace*)
                                     (- *width* (min 100 (- *width* 152))) (min 100 (- *width* 152)))))
        for lit = (eq key (first *menu*))
        when lit do (paint s x 1 w 17 #x333399)
                    (paint s x 0 w 1 #x6666cc) (paint s x 18 w 1 #x1c1c54)
        do (label s name (+ x (truncate w 2)) 14 (if lit #xffffff 0) "middle" 12 (max 1 (- w 4)))
        collect (make-node :x x :y 0 :width w :height 20 :value (list :title key x))))
(defun render ()
  (with-output-to-string (s)
    (format s "<svg xmlns='http://www.w3.org/2000/svg' width='~d' height='~d'>" *width* *height*)
    (paint s 0 0 *width* *height* #x666699)
    (when *picture*
      (format s "<image href='picture' x='0' y='20' width='~d' height='~d' preserveAspectRatio='~a'/>"
              *width* (- *height* 20)
              (cond ((equal *position* "fit") "xMidYMid meet")
                    ((equal *position* "center") "center")
                    ((equal *position* "tile") "tile")
                    (t "xMidYMid slice"))))
    (let* ((icons (loop for entry in (layout *items* *places* *width* (- *height* 20))
                        collect (icon s entry)))
           (children (append (bar s) (reverse icons))))
      (push (strip s) children)
      (when *menu*
        (write-string "<rect data-surface='menu' width='1' height='0' fill='#000000'/>" s)
        (destructuring-bind (key x y items) *menu*
          (declare (ignore key))
          (push (draw-menu s items x y (min 178 *width*) *highlight*) children)))
      (when *alert* (push (alert-node s) children))
      (setf *tree* (make-node :x 0 :y 0 :width *width* :height *height* :children children)))
    (write-string "</svg>" s)))
(defun dismiss () (setf *strip-held* nil *alert* nil *alert-held* nil *menu* nil *highlight* nil *drag* nil *menu-held* nil))
(defun popup (key x y)
  (dismiss)
  (let ((items (case key
                  (:status (list (list :label (clock-label) :enabled nil)
                                 (list :label "About LispM" :action :about)))
                  (:special ' ((:label "Shut Down" :action :quit)))
                  (:system (append '((:label "About LispM" :action :about))
                                   (when *gen1* (loop for name in *essential* for i from 0 collect (list :label name :action :launch :index i)))))
                  (:workspace (workspace-items))
                  (otherwise
                   (append (when (and *selection* (eq key :context))
                             (if *gen1* '((:label "Open" :action :open) :separator) '((:label "Open (unavailable)" :enabled nil) :separator)))
                           (list (list :label "Arrange Icons" :action :arrange :enabled (not (null *places*)))))))))
    (setf *menu* (list key (max 0 (min x (- *width* 178)))
                       (max 0 (min y (- *height* (nth-value 1 (menu-rows items))))) items))))
(defun open-desktop-item (id)
  (dismiss)
  (if *gen1* (setf *launch* (if (eq id :trash) -2 -1))
      (setf *alert* "Open unavailable without Finder")))
(defun choose (i)
  (let ((item (and i (nth i (fourth *menu*)))))
    (dismiss)
    (when (menu-enabled item)
      (case (getf item :action)
        (:open (open-desktop-item *selection*))
        (:about (setf *alert* "About LispM"))
        (:launch (setf *launch* (getf item :index)))
        (:select (switch-space (getf item :index)))
        (:new (new-space))
        (:close (close-space))
        (:arrange (setf *places* nil))
        (:quit (setf *quit* t))))))
(defun drop-icon (key x y)
  (let* ((w *width*) (h (- *height* 20))
         (grid (layout *items* *places* w h))
         (others (remove key grid :key #'caar))
         (place (snap x y w h (mapcar #'cdr others))))
    (unless (equal (place-xy place w h) (cdr (find key grid :key #'caar)))
      (setf *places* (acons key place
                      (loop for ((id . spec) left top) in others
                            collect (cons id (xy-place left top w h))))))))
(defun move-selected (dx dy)
  (when *selection*
    (let ((here (cdr (find *selection* (layout *items* *places* *width* (- *height* 20)) :key #'caar))))
      (loop for i from 1 to 8
            while (equal here (cdr (find *selection* (layout *items* *places* *width* (- *height* 20)) :key #'caar)))
            do (drop-icon *selection* (+ (first here) (* dx i 80))
                          (+ (second here) (* dy i (+ 18 (cell-height)))))))))
(defun event (op x y)
  (let ((target (and *tree* (hit *tree* x y))))
    (destructuring-bind (&optional kind id left top) (and (listp target) target)
      (cond
        ((equal op "resume") (setf *quit* nil) (dismiss))
        ((equal op "tick") nil)
        ((equal op "visit") (let ((i (position x *spaces* :key #'car))) (when i (dismiss) (switch-space (1+ i)))))
        ((equal op "size") (let ((alert *alert*)) (dismiss) (setf *alert* alert)) (setf *width* x *height* y))
        ((equal op "cancel") (dismiss))
        (*alert*
         (cond ((and (equal op "key") (member x '(36 53))) (dismiss))
               ((equal op "down") (setf *alert-held* (eq target :ok)))
               ((equal op "up")
                (when (and *alert-held* (eq target :ok)) (dismiss))
                (setf *alert-held* nil))))
        ((and (eq kind :strip) (equal op "down"))
         (dismiss)
         (if (or *collapsed* (< x 23) (>= x 104))
             (setf *strip-held* t)
             (popup :status 22 (- *height* 64))))
        (*strip-held*
          (when (equal op "up")
            (when (and (eq kind :strip) (or *collapsed* (< x 23) (>= x 104)))
              (setf *collapsed* (not *collapsed*)))
            (setf *strip-held* nil)))
        ((equal op "context") (popup :context x y))
        ((equal op "scroll")
         (when *menu* (event "key" (if (minusp x) 126 125) 0)))
        ((equal op "key")
         ;; Native virtual key codes. Shift=1, Control=2, Option=4.
         (cond
           ((and (= y 6) (not *menu*))
            (case x (3 (move-selected 1 0)) (11 (move-selected -1 0))
                    (45 (move-selected 0 1)) (35 (move-selected 0 -1))))
           (t
            (cond ((and (= y 1) (= x 48)) (setf x 126))
                  ((and (= y 2) (= x 5)) (setf x 53))
                  ((and (member y '(2 4)) (member x '(45 35))) (setf x (if (= x 45) 125 126)))
                  ((and (= y 2) (member x '(3 11))) (setf x (if (= x 3) 124 123))))
             (case x
               (53 (dismiss) (setf *selection* nil))
               ((123 124)
                (unless *menu*
                  (setf *selection* (car (nth (modal-cycle (position *selection* *items* :key #'car)
                                                          (if (= x 123) -1 1) (length *items*)) *items*))))
                (when (and *menu* (member (first *menu*) '(:system :view :special :workspace)))
                  (let* ((keys '(:system :view :special :workspace))
                         (index (mod (+ (position (first *menu*) keys) (if (= x 123) -1 1)) 4)))
                    (popup (nth index keys) (nth index (list 0 34 84 (- *width* 100))) 19))))
               (36 (cond (*menu* (choose *highlight*)) ((and *gen1* *selection*) (open-desktop-item *selection*))))
               ((125 126 48)
                (let ((step (if (member x '(123 126)) -1 1)))
                  (if *menu*
                      (let ((items (fourth *menu*)))
                        (setf *highlight* (modal-cycle *highlight* step (length items)
                                           (lambda (i) (menu-enabled (nth i items))))))
                      (setf *selection* (car (nth (modal-cycle (position *selection* *items* :key #'car)
                                                           step (length *items*)) *items*))))))))))
        ((and (equal op "double") (eq kind :icon))
         (open-desktop-item id))
        ((and (or (equal op "down") (and *menu-held* (equal op "drag"))) (eq kind :title))
         (popup id left 19)
         (setf *menu-held* t))
        (*menu*
         (cond ((eq kind :row)
                (setf *highlight* (and (menu-enabled (nth id (fourth *menu*))) id))
                (cond ((equal op "down") (setf *menu-held* t))
                      ((and *menu-held* (equal op "up")) (choose id))))
               ((equal op "down") (dismiss))
               (t (setf *highlight* nil)
                  (when (equal op "up") (setf *menu-held* nil)))))
        ((equal op "down")
         (setf *selection* (and (eq kind :icon) id)
               *drag* (and *selection* (list id (- x left) (- y top) x y))))
        ((and *drag* (member op '("drag" "up") :test #'equal))
         (destructuring-bind (key dx dy start-x start-y) *drag*
           (when (or (>= (abs (- x start-x)) 3) (>= (abs (- y start-y)) 3))
             (drop-icon key (- x dx) (- y dy 20)))
           (when (equal op "up") (setf *drag* nil))))))))
