;;;; SPDX-License-Identifier: AGPL-3.0-or-later
(defpackage :example (:use :cl :lispm.sdk :lsi))
(in-package :example)
(define-application palette :identifier "org.example.canvas"
  :interface main :initial (:level 65 :invert nil))
(define-window panel ("Inspector" 260 104)
  (column (checkbox "Reverse colors" :invert) (slider :level)))
(define-method (palette :launch) () (show-window 'panel :parent 1))
(define-window main ("Canvas" 400 240)
  (group-box
   (canvas (lambda (x y w h)
             (rect x y w h #xffffff)
             (dotimes (i 16)
               (let ((height (floor (* h (state :level) (1+ i)) 1600)))
                 (rect (+ x (floor (* i w) 16)) (+ y h (- height))
                       (max 1 (- (floor w 16) 2)) height
                       (if (state :invert) #x994433 #x444477)))))
           (lambda (op x y)
             (declare (ignore y))
             (when (member op '(:down :drag))
               (setf (state :level) (min 100 (max 0 (round (* 100 x) *width*)))))))))
