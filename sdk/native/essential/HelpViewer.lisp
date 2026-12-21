;;;; SPDX-License-Identifier: AGPL-3.0-or-later
(defpackage :essential (:use :cl :lispm.sdk :lsi))
(in-package :essential)

(define-application program :identifier "org.lispm.helpviewer" :interface main
 :initial (:status "Ready" :output "" :page 0))

(defun refresh () (request-output "help.read" (princ-to-string (state :page))))
(define-method (program :launch) () (refresh))

(define-window main ("Help Viewer" 660 540)

(pane-layout '(30 -1 34 18) (label "LispM Offline Help" :size 20) (multiline-text :output :editable nil)
 (row (button "Previous" (lambda () (setf (state :page) (max 0 (1- (state :page)))) (refresh)))
      (label (format nil "Page ~d" (1+ (state :page))))
      (button "Next" (lambda () (unless (equal (state :output) "") (incf (state :page)) (refresh)))) )
 (status-bar :status))
)

(application-command "Reload Page" #'refresh)
