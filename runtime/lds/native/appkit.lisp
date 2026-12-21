;;;; Direct ports from sdk/lispm-ui-controls.el, lispm-ui-draw.el and lispm-ui-layout.el
;;;; Copyright (C) 2026 Ryan.K.
;;;; SPDX-License-Identifier: AGPL-3.0-or-later
(defpackage :lispm.appkit
  (:use :cl)
  (:export :bevel :grid-columns :grid-move :make-control :control-bounds
           :control-state :pointer :make-tracker :tracker-pressed))
(in-package :lispm.appkit)

(defun grid-columns (total cell &optional gap)
  (let ((g (max 0 (or gap 0))) (cw (max 1 (or cell 1))))
    (max 1 (truncate (+ (max 0 (or total cw)) g) (+ cw g)))))

(defun grid-move (index direction count columns)
  (when (plusp count)
    (let ((i (if (integerp index) (max 0 (min index (1- count))) 0))
          (cols (max 1 columns)))
      (case direction
        (:right (min (1- count) (1+ i))) (:left (max 0 (1- i)))
        (:down (min (1- count) (+ i cols))) (:up (max 0 (- i cols)))
        (:home 0) (:end (1- count)) (otherwise i)))))

;; One tracker per live surface. Replacing the surface drops capture.
;; Port of lispm-ui-same-target-p, lispm-ui-pressed-p and lispm-ui-press.
(defstruct control bounds command (enabled t))
(defstruct tracker captured pressed)
(defun control-state (control tracker)
  (cond ((not (control-enabled control)) :disabled)
        ((eq control (tracker-pressed tracker)) :pressed)
        (t :normal)))
(defun pointer (tracker controls event x y)
  (let* ((hit (find-if (lambda (c)
                         (destructuring-bind (l top r b) (control-bounds c)
                           (and (<= l x) (< x r) (<= top y) (< y b))))
                       controls :from-end t))
         (target (and hit (control-enabled hit) hit))
         (over (and target (eq target (tracker-captured tracker)))))
    (ecase event
      (:down (setf (tracker-captured tracker) target
                   (tracker-pressed tracker) target))
      (:drag (setf (tracker-pressed tracker) (and over target)))
      ((:up :cancel)
       ;; Release before dispatch, even when the command signals or re-enters.
       (setf (tracker-captured tracker) nil (tracker-pressed tracker) nil)
       (when (and over (eq event :up) (control-command target))
         (funcall (control-command target)))))))

(defun bevel (x y w h state)
  (destructuring-bind (edge dark light inner face shadow shade)
      (ecase state (:pressed '(17 68 68 102 136 153 187))
                   (:disabled '(153 153 204 204 204 204 204))
                   (:normal '(102 51 204 255 204 153 119)))
    (with-output-to-string (s)
      (labels ((rect (a b c d gray)
                 (format s "<rect x='~d' y='~d' width='~d' height='~d' fill='#~6,'0X'/>"
                         (+ x a) (+ y b) c d (* gray #x010101)))
               (row (a b r g) (rect a r (1+ (- b a)) 1 g))
               (col (c a b g) (rect c a 1 (1+ (- b a)) g)))
        (rect 0 0 w h face)
        (row 1 (- w 2) 1 light) (col 1 1 (- h 2) light)
        (row 2 (- w 3) 2 inner) (col 2 2 (- h 3) inner)
        (col (- w 3) 2 (- h 3) shadow) (row 2 (- w 3) (- h 3) shadow)
        (col (- w 2) 1 (- h 2) shade) (row 1 (- w 2) (- h 2) shade)
        (row 0 (1- w) 0 edge) (col 0 0 (1- h) edge)
        (col (1- w) 1 (1- h) dark) (row 1 (1- w) (1- h) dark)))))

(in-package :lispm.appkit)
(defun window-chrome (w h active)
  ;; Content starts at (3,22). Reserve the lower border for resizing.
  (with-output-to-string (s)
    (format s "<svg xmlns='http://www.w3.org/2000/svg' width='~d' height='~d'>" w h)
    (flet ((box (x y width height color)
             (format s "<rect x='~d' y='~d' width='~d' height='~d' fill='#~6,'0X'/>"
                     x y width height color)))
      (write-string (bevel 0 0 w h :normal) s)
      (box 3 3 (- w 6) (- h 6) #xcccccc)
      (box 2 2 (- w 4) 18 #xdddddd)
      (box 1 1 (- w 3) 1 #xffffff)
      (box 2 21 (- w 4) 1 #x555555)
      (when active
        (loop for y from 5 to 17 by 2 do
          (box 23 y (- w 64) 1 #x888888)
          (box 23 (1+ y) (- w 64) 1 #xffffff)))
      (dolist (x (list 5 (- w 36) (- w 18)))
        (box x 5 13 13 #x555555)
        (box (1+ x) 6 11 11 #xffffff)
        (box (+ x 2) 7 10 10 (if active #xaaaaaa #xdddddd)))
      (box 7 7 9 9 #xcccccc)
      (box (- w 33) 8 7 2 0)
      (box (- w 15) 8 7 7 0)
      (box (- w 14) 9 5 5 #xdddddd)
      (when (> h 24) (dotimes (i 4) (box (- w 5 (* i 3)) (- h 3) 2 2 #x555555))))
    (write-string "</svg>" s)))

;;; Canvas controls. All drawing stays in integer logical points so the same
;;; artwork works in retained LDS scenes and in offscreen widget tests.
(export '(choice-mark tab-face range-face))
(defun choice-mark (paint x y radio selected mode)
  (let ((ink (if (eq mode :disabled) #x929292 #x242548))
        (paper (case mode (:disabled #xcccccc) (:pressed #xb0b3d2) (t #xffffff))))
    (flet ((box (a b w h color) (funcall paint (+ x a) (+ y b) w h color)))
      (if radio
          (loop for inset in '(4 2 1 1 0 0 0 0 0 1 1 2 4) for row from 0
                do (box inset row (- 13 (* 2 inset)) 1
                        (if (< row 7) #x505050 #x999999))
                   (when (<= 1 row 11)
                     (box (1+ inset) row (- 11 (* 2 inset)) 1 paper)))
          (progn (box 0 0 13 13 #x555555)
                 (box 1 1 12 12 #x999999)
                 (box 2 2 10 10 paper)))
      (when selected
        (if radio
            (progn (box 5 4 3 5 ink) (box 4 5 5 3 ink))
            (progn (dotimes (i 3) (box (+ 3 i) (+ 6 i) 2 2 ink))
                   (dotimes (i 6) (box (+ 5 i) (- 8 i) 2 2 ink))))))))

(defun tab-face (paint x y w h active mode)
  (when (and (>= w 8) (>= h 6))
    (let ((color (cond ((eq mode :pressed) #xb1b2c3) (active #xe5e5e5) (t #xbababa))))
      (funcall paint x (+ y 2) w (- h 2) #x555555)
      (funcall paint (+ x 2) y (- w 4) 2 #x666666)
      (funcall paint (1+ x) (+ y 2) (- w 2) (- h 3) #xffffff)
      (funcall paint (+ x 2) (+ y 3) (- w 3) (- h (if active 3 4)) color)
      (when active (funcall paint (+ x 3) (1+ y) (- w 6) 2 #x474a82)))))

(defun range-face (paint stream x y w h value mode)
  (when (and (>= w 14) (>= h 8))
    (let* ((mid (+ y (floor h 2))) (thumb-height (min 19 h))
           (left (+ x (round (* (- w 12) value) 100)))
           (top (- mid (floor thumb-height 2))))
      (funcall paint x (- mid 2) w 5 #xffffff)
      (funcall paint x (- mid 2) (1- w) 4 #x555555)
      (funcall paint (1+ x) (1- mid) (- w 2) 2 #x999999)
      (write-string (bevel left top 12 thumb-height mode) stream)
      (funcall paint (+ left 5) (+ top 3) 1 (- thumb-height 6) #x666666)
      (funcall paint (+ left 6) (+ top 3) 1 (- thumb-height 6) #xffffff))))
