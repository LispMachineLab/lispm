;;;; SPDX-License-Identifier: AGPL-3.0-or-later
(load (merge-pathnames "appkit.lisp" *load-truename*))
(load (merge-pathnames "desktop.lisp" *load-truename*))
(defparameter *desktop-mode* (member "--desktop" sb-ext:*posix-argv* :test #'equal))
(progn
  (dolist (file '("draw.lisp" "build/art.lisp" "surface.lisp"))
    (load (merge-pathnames file *load-truename*))))
(in-package :lispm.native)
(defvar *tracker*)
(defvar *button*)
(defvar *actions* 0)
(defun scene (w h)
  ;; Single AppKit control exerciser. No application icons or shell.
  (let ((x (floor (- w 96) 2)) (y (floor (- h 30) 2)))
    (setf *tracker* (lispm.appkit:make-tracker)
          *button* (lispm.appkit:make-control
                    :bounds (list x y (+ x 96) (+ y 30))
                    :command (lambda () (incf *actions*))))
    (format t "{\"width\":~d,\"height\":~d,\"prefix\":\"<svg xmlns='http://www.w3.org/2000/svg' width='~d' height='~d'><rect width='~d' height='~d' fill='#666699'/>\",\"suffix\":\"</svg>\",\"icons\":[[\"ok\",[~d,~d,~d,~d],\"~a\",\"~a\"]],\"steps\":[[\"ok\",\"ok\"],[\"ok\",\"ok\"]]}~%"
            w h w h w h x y (+ x 96) (+ y 30)
            (lispm.appkit:bevel x y 96 30 :normal) (lispm.appkit:bevel x y 96 30 :pressed))
    (finish-output)))

;; Negative distances encode the far edge, including a zero offset.
(defun offsets (place)
  (list (if (getf place :right) (lognot (getf place :right)) (getf place :left))
        (if (getf place :bottom) (lognot (getf place :bottom)) (getf place :top))))
(defun restore-place (id x y)
  (push (list id (if (minusp x) :right :left) (if (minusp x) (lognot x) x)
                 (if (minusp y) :bottom :top) (if (minusp y) (lognot y) y)) *places*))
(loop for line = (read-line *standard-input* nil) while line do
  (let* ((split (position #\Space line))
         (op (subseq line 0 split))
         (mid (position #\Space line :start (1+ split)))
         (x (parse-integer line :start (1+ split) :end mid))
         (y (parse-integer line :start (1+ mid))))
    (cond
      ((equal op "chrome") (write-line (lispm.appkit::window-chrome x (abs y) (plusp y))) (finish-output))
      ((equal op "strip") (setf *collapsed* (= x 1)))
      ((equal op "space")
       (when *spaces* (setf (cdr (current-space)) *places*))
       (when (= x 1) (setf *spaces* nil))
       (setf *spaces* (append *spaces* (list (list y))) *workspace* x *places* nil))
      ((equal op "workspace")
       (setf *next-id* y *count* (length *spaces*))
       (switch-space x))
      ((equal op "restore-home") (restore-place :home x y))
      ((equal op "restore-trash") (restore-place :trash x y))
      (cl-user::*desktop-mode*
       (when (equal op "snapshot")
         (setf (cdr (current-space)) *places*)
         (format t "[~d,~d,[" *workspace* *next-id*)
         (loop for (key . places) in *spaces* for index from 0 do
           (unless (zerop index) (write-char #\,))
           (format t "[~d,[~{~d~^,~}]]" key (when places
                     (loop for id in '(:home :trash) append (offsets (cdr (assoc id places)))))))
         (format t "],~d]~%" (if *collapsed* 1 0))
         (finish-output))
       (unless (equal op "snapshot")
       (event op x y)
       (when *launch* (format t "launch ~d " *launch*) (setf *launch* nil))
       (write-line (if *quit* "quit" (render)))
       (finish-output)))
      ((equal op "size")
        (progn (assert (and (<= 120 x 8192) (<= 60 y 8192))) (scene x y)))
        (t
          (lispm.appkit:pointer *tracker* (list *button*)
            (cdr (assoc op '(("down" . :down) ("drag" . :drag) ("up" . :up)
                             ("cancel" . :cancel)) :test #'equal)) x y)
          (format t "{\"pressed\":~a,\"actions\":~d}~%"
                  (if (lispm.appkit:tracker-pressed *tracker*) "true" "false") *actions*)
          (finish-output)))))
