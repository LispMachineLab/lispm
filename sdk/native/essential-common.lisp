;;;; SPDX-License-Identifier: AGPL-3.0-or-later
(in-package :essential)
(defun call* (method callback &rest args)
  (handler-case
      (apply #'invoke-service method
             (lambda (task)
               (if (eq (status task) :success)
                   (progn (setf (state :status) "Ready") (when callback (funcall callback (result task))))
                   (setf (state :status) (format nil "~a: ~a" (status task) (result task)))))
             args)
    (error (e) (setf (state :status) (princ-to-string e)))))
(defun display-result (value) (setf (state :output) value))
(defun request-output (method &rest args) (apply #'call* method #'display-result args))
(defun act (title method &rest args)
  (button title (lambda () (apply #'request-output method (mapcar (lambda (x) (if (keywordp x) (state x) x)) args)))))
(defun copy-text (key)
  (button "Copy" (lambda () (call* "clipboard.copy" nil (state key)))))
(defun paste-text (key)
  (button "Paste" (lambda () (call* "clipboard.paste" (lambda (text) (setf (state key) text))))))
(defun split-lines (text) (remove "" (text-lines text) :test #'equal))
(defun refresh-list (method &rest args)
  (apply #'call* method (lambda (text) (setf (state :items) (split-lines text) (state :selected) nil)) args))
(defun choose-list (items key &optional (action nil))
  (apply #'column
    (or (loop for item in items for idx from 0 collect
             (let ((value item))
               (button (if (equal (state key) item) (concatenate 'string "> " item) item)
                 (lambda () (setf (state key) value) (when action (funcall action value))))))
        (list (label "Empty")))))
