;;;; SPDX-License-Identifier: AGPL-3.0-or-later
;;;; Copyright (C) 2026 Ryan.K. Port of sdk/lispm-ui-{draw,menu,modal}.el
(in-package :lispm.appkit)
(export '(paint edges label modal-cycle menu-enabled menu-rows draw-menu
          make-node hit node-value))
(defun paint (s x y w h color)
  (when (and color (plusp w) (plusp h))
    (format s "<rect x='~d' y='~d' width='~d' height='~d' fill='#~6,'0X'/>" x y w h color)))
(defun edges (s x y w h lit shade)
  (loop for i below (max (length lit) (length shade))
        for l = (+ x i) for top = (+ y i)
        for dx = (- w 1 i i) for dy = (- h 1 i i)
        while (and (>= dx 0) (>= dy 0)) do
          (paint s l (+ top dy) (1+ dx) 1 (nth i shade))
          (paint s (+ l dx) top 1 (1+ dy) (nth i shade))
          (paint s l top dx 1 (nth i lit))
          (paint s l top 1 dy (nth i lit))))
(defun label (s str x baseline ink &optional (anchor "middle") (size 12) (limit 0))
  (format s "<text x='~d' y='~d' text-anchor='~a' font-size='~d' data-clip-width='~d' fill='#~6,'0X'>" x baseline anchor size limit ink)
  (loop for c across str do
    (case c (#\< (write-string "&lt;" s)) (#\> (write-string "&gt;" s))
          (#\& (write-string "&amp;" s)) (otherwise (write-char c s))))
  (write-string "</text>" s))
(defun modal-cycle (index step count &optional ok)
  (when (plusp count)
    (let ((at (or index (if (plusp step) -1 count))))
      (if ok (loop repeat count do (setf at (mod (+ at (signum step)) count))
                   when (funcall ok at) return at)
          (mod (+ at step) count)))))
(defun menu-enabled (item)
  (and (listp item) (or (getf item :action) (getf item :submenu)
                        (loop for k in item by #'cddr thereis (eq k :value)))
       (getf item :enabled t)))
(defun menu-rows (items)
  (let ((y 0))
    (values (loop for item in items collect
              (prog1 y (incf y (if (eq item :separator) 6 16)))) y)))
;; Surface-space bounds replace frame and posn-string lookups. Children
;; are stored front first, with parent clipping and no native widget state.
(defstruct node x y width height children value)
(defun hit (node x y)
  (when (and (<= (node-x node) x) (< x (+ (node-x node) (node-width node)))
             (<= (node-y node) y) (< y (+ (node-y node) (node-height node))))
    (or (some (lambda (child) (hit child x y)) (node-children node))
        (node-value node))))
(defun draw-menu (s items x y w highlight)
  (multiple-value-bind (tops h) (menu-rows items)
    (paint s x y w h #xdddddd)
    (edges s x y w h '(#xffffff) '(#x999999))
    (make-node :x x :y y :width w :height h :value :menu
      :children
      (loop for item in items for dy in tops for i from 0 for top = (+ dy y)
            for lit = (eql i highlight)
            if (eq item :separator) do
              (paint s x (+ top 2) w 1 #x888888)
              (paint s x (+ top 3) w 1 #xffffff)
            else collect
              (progn
                (when lit
                  (paint s x top w 16 #x333399)
                  (paint s x top 1 16 #x6666cc)
                  (paint s (+ x w -1) top 1 16 #x1c1c54))
                (when (getf item :checked)
                  (label s "✓" (+ x 4) (+ top 12) (if lit #xffffff 0) "start"))
                (label s (getf item :label) (+ x 21) (+ top 12)
                       (cond (lit #xffffff) ((menu-enabled item) 0) (t #x777777)) "start" 12 (max 1 (- w 26)))
                (make-node :x x :y top :width w :height 16 :value (list :row i)))))))
