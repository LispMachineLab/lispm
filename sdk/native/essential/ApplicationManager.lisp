;;;; SPDX-License-Identifier: AGPL-3.0-or-later
(defpackage :essential (:use :cl :lispm.sdk :lsi))
(in-package :essential)

(define-application program :identifier "org.lispm.applicationmanager" :interface main
 :initial (:status "Ready" :output "" :items nil :selected nil :offset 0 :target "" :bundle ""))

(defun refresh () (refresh-list "packages.list"))
(defun operation (op arg) (call* op (lambda (v) (display-result v) (refresh)) arg))
(define-method (program :launch) () (refresh))

(define-window main ("Application Manager" 740 490)

(pane-layout '(32 -3 34 34 34 -1 18) (row (button "Refresh" #'refresh) (label "Installed .lapp bundles"))
  (scroll-view :offset (loop for item in (state :items) collect
     (let ((v item)) (button v (lambda () (setf (state :target) (subseq v 0 (position #\Space v))))))) :visible 5)
  (row (text-field :target) (act "Details" "packages.details" :target)
       (button "Launch" (lambda () (operation "packages.launch" (state :target))))
       (button "Terminate" (lambda () (operation "packages.terminate" (state :target)))))
  (row (label "Incoming bundle") (text-field :bundle)
       (button "Install" (lambda () (operation "packages.install" (state :bundle))))
       (button "Update" (lambda () (operation "packages.update" (state :bundle)))))
  (row (button "Uninstall" (lambda () (operation "packages.uninstall" (state :target))))
       (button "Rollback" (lambda () (operation "packages.rollback" (state :target)))))
  (multiline-text :output :editable nil) (status-bar :status))
)

(application-command "Refresh Apps" #'refresh)
