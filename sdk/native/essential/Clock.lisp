;;;; SPDX-License-Identifier: AGPL-3.0-or-later
(defpackage :essential (:use :cl :lispm.sdk :lsi))
(in-package :essential)

(define-application program :identifier "org.lispm.clock" :interface main
 :initial (:status "Ready" :output "" :now "" :elapsed "0.0 s" :duration "60" :remaining "" :started nil :deadline nil :stored 0d0))

(defun mono () (/ (get-internal-real-time) (float internal-time-units-per-second 1d0)))
(defun tick ()
  (multiple-value-bind (s m h day month year) (decode-universal-time (get-universal-time))
    (declare (ignore day month year)) (setf (state :now) (format nil "~2,'0d:~2,'0d:~2,'0d" h m s)))
  (setf (state :elapsed) (format nil "~,1f s" (+ (state :stored) (if (state :started) (- (mono) (state :started)) 0))))
  (when (state :deadline)
    (let ((left (- (state :deadline) (mono))))
      (setf (state :remaining) (format nil "~,1f s" (max 0 left)))
      (when (<= left 0) (setf (state :deadline) nil (state :status) "Timer finished") (show-alert "Timer finished")))))
(define-method (program :launch) () (tick))
(define-method (program :tick) () (tick))

(define-window main ("Clock" 460 264)

(pane-layout '(-1 42 34 34 36 18) (label :now :size 36) (label :elapsed :size 24)
 (row (button "Start / Pause" (lambda () (if (state :started) (progn (incf (state :stored) (- (mono) (state :started))) (setf (state :started) nil)) (setf (state :started) (mono)))))
      (button "Reset" (lambda () (setf (state :started) nil (state :stored) 0d0))))
 (row (label "Seconds") (text-field :duration) (button "Countdown" (lambda ()
     (handler-case (let ((n (parse-integer (state :duration)))) (assert (<= 1 n 86400)) (setf (state :deadline) (+ (mono) n))) (error () (setf (state :status) "Enter 1–86400 seconds")))))
      (button "Cancel" (lambda () (setf (state :deadline) nil (state :remaining) ""))))
 (label :remaining :size 24) (status-bar :status))
)

(application-command "Reset Stopwatch" #'(lambda () (setf (state :started) nil (state :stored) 0d0)))
