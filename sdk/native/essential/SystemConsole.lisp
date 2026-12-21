;;;; SPDX-License-Identifier: AGPL-3.0-or-later
(defpackage :essential (:use :cl :lispm.sdk :lsi))
(in-package :essential)

(define-application program :identifier "org.lispm.systemconsole" :interface main
 :initial (:status "Ready" :output "" :query "" :raw ""))

(defun refresh () (call* "logs.read" (lambda (v) (setf (state :raw) v) (filter-logs))))
(defun filter-logs () (setf (state :output) (format nil "~{~a~%~}" (remove-if-not
    (lambda (s) (search (state :query) s :test #'char-equal)) (text-lines (state :raw))))))
(define-method (program :launch) () (refresh))

(define-window main ("System Console" 720 440)

(pane-layout '(34 -1 34 18) (row (label "Filter") (text-field :query) (button "Apply" #'filter-logs)
             (button "Refresh" #'refresh))
 (multiline-text :output :editable nil)
 (row (copy-text :output) (act "Export" "data.write" "Console.txt" :output)) (status-bar :status))
)

(application-command "Refresh Log" #'refresh)
