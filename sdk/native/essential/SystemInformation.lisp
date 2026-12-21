;;;; SPDX-License-Identifier: AGPL-3.0-or-later
(defpackage :essential (:use :cl :lispm.sdk :lsi))
(in-package :essential)

(define-application program :identifier "org.lispm.systeminformation" :interface main
 :initial (:status "Ready" :output "" ))
(define-method (program :launch) () (request-output "info.read"))
(define-window main ("System Information" 580 400)

(pane-layout '(30 -1 34 18) (label "System Information" :size 20) (multiline-text :output :editable nil)
 (row (act "Refresh" "info.read") (copy-text :output) (act "Export report" "data.write" "Report.txt" :output))
 (status-bar :status))
)

(application-command "Refresh Report" #'(lambda () (request-output "info.read")))
