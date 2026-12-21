;;;; SPDX-License-Identifier: AGPL-3.0-or-later
(defpackage :essential (:use :cl :lispm.sdk :lsi))
(in-package :essential)

(define-application program :identifier "org.lispm.taskmanager" :interface main
 :initial (:status "Ready" :output "" :target ""))

(define-method (program :launch) () (request-output "tasks.list"))

(define-window main ("Task Manager" 700 460)

(pane-layout '(34 -1 34 34 18) (row (button "Refresh" (lambda () (request-output "tasks.list")))
             (button "Kernel statistics" (lambda () (statistics (lambda (task) (display-result (result task)))))))
 (multiline-text :output :editable nil)
 (row (label "Task or app ID") (text-field :target))
 (row (act "Cancel task" "tasks.cancel" :target) (act "Terminate app" "tasks.terminate" :target))
 (status-bar :status))
)

(application-command "Refresh Tasks" #'(lambda () (request-output "tasks.list")))
