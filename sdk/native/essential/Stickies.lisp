;;;; SPDX-License-Identifier: AGPL-3.0-or-later
(defpackage :essential (:use :cl :lispm.sdk :lsi))
(in-package :essential)

(define-application program :identifier "org.lispm.stickies" :interface main
 :initial (:review nil :status "Ready" :output "" :note "Note.txt" :active "" :text "" :saved "" :items nil :offset 0 :writing nil))

(defun save-note ()
  (when (and (plusp (length (state :active))) (not (state :writing)) (not (equal (state :text) (state :saved))))
    (let ((snapshot (state :text)))
      (setf (state :writing) t)
      (invoke-service "data.write" (lambda (task) (setf (state :writing) nil)
          (if (eq (status task) :success) (setf (state :saved) snapshot) (setf (state :status) (result task))))
        (state :active) snapshot))))
(defun open-note ()
  (if (or (state :writing) (not (equal (state :text) (state :saved))))
      (setf (state :status) "Wait for autosave")
      (let ((name (state :note)))
        (call* "data.read" (lambda (v) (setf (state :active) name (state :text) v (state :saved) v)) name))))
(defun create-note () (let ((name (state :note))) (call* "data.create" (lambda (v) (declare (ignore v)) (open-note) (refresh-list "data.list" "")) name "")))
(define-method (program :tick) () (save-note))
(define-method (program :launch) () (refresh-list "data.list" ""))

(define-window main ("Stickies" 496 380)

(if (state :review)
    (pane-layout '(-1 26 34 -1)
      (label "") (label "Unsaved changes. Save before closing, or discard these edits.")
      (row (button "Keep editing" (lambda () (setf (state :review) nil)))
           (button "Discard and close" (lambda () (setf (state :text) (state :saved) (state :review) nil)
                                          (window-command 1 :close)) :enabled (not (state :writing))))
      (label ""))
    (pane-layout '(34 24 -1 34 18) (row (text-field :note) (button "New" #'create-note) (button "Open" #'open-note)
              (button "Save" #'save-note) (button "Refresh" (lambda () (refresh-list "data.list" ""))))
 (row (label :active) (label (if (equal (state :text) (state :saved)) "Saved" "Unsaved")))
 (split .25 (scroll-view :offset (loop for i in (state :items) collect
   (let ((v i)) (button v (lambda () (setf (state :note) v) (open-note)))))) (multiline-text :text))
 (row (copy-text :text) (paste-text :text) (act "Delete to recovery" "data.delete" :active))
 (status-bar :status)))
)

(application-command "Save Note" #'save-note)

(protect-edits (lambda () (or (state :writing) (not (equal (state :text) (state :saved)))))
               (lambda () (setf (state :review) t)))
