;;;; SPDX-License-Identifier: AGPL-3.0-or-later
(defpackage :example (:use :cl :lispm.sdk :lsi))
(in-package :example)
(define-application counter :identifier "org.example.counter"
  :interface main :initial (:count 0))
(define-method (counter :launch) ()
  (derive :summary '(:count) (lambda () (format nil "Count   ~d" (state :count)))))
(define-method (counter :increment) () (incf (state :count)))
(define-window main ("Counter" 320 138)
  (column (label :summary :size 21)
          (row (button "Increment" :increment)
               (button "Reset" (lambda () (setf (state :count) 0))))
          (status-bar "Tab to navigate. Return to activate.")))
