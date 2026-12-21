;;;; SPDX-License-Identifier: AGPL-3.0-or-later
(defpackage :essential (:use :cl :lispm.sdk :lsi))
(in-package :essential)

(define-application program :identifier "org.lispm.charactermap" :interface main
 :initial (:status "Ready" :output "" :base 32 :query "0041" :char "A" :description "U+0041" :name ""))

(defun select-code (n)
  (let ((c (and (<= 0 n #x10ffff) (not (<= #xd800 n #xdfff)) (code-char n))))
    (if c (setf (state :char) (string c) (state :description) (format nil "U+~4,'0X ~a" n (or (char-name c) "Unnamed"))) (setf (state :status) "Invalid code point"))))
(defun goto-code () (handler-case (let ((n (parse-integer (state :query) :radix 16)))
      (select-code n) (when (<= 0 n #x10ffff) (setf (state :base) n))) (error () (setf (state :status) "Invalid hex code"))))
(defun find-name () (let ((found (loop for n from (state :base) below (min #x110000 (+ (state :base) 4096))
        for c = (code-char n) when (and c (char-name c) (search (state :name) (char-name c) :test #'char-equal)) return n)))
    (if found (progn (setf (state :base) found) (select-code found)) (setf (state :status) "No match in next 4096 code points"))))

(define-window main ("Character Map" 580 460)

(pane-layout '(34 -1 34 44 22 34) (row (text-field :query) (button "Go hex" #'goto-code) (text-field :name) (button "Find name" #'find-name))
 (apply #'grid 8 (loop for n from (state :base) below (min #x110000 (+ (state :base) 48))
    collect (let ((i n)) (button (if (graphic-char-p (code-char i)) (string (code-char i)) (format nil "~4,'0X" i)) (lambda () (select-code i))))))
 (row (button "Previous" (lambda () (setf (state :base) (max 0 (- (state :base) 48)))))
      (button "Next" (lambda () (setf (state :base) (min #x10ffff (+ (state :base) 48))))))
 (label :char :size 32) (label :description) (row (copy-text :char) (status-bar :status)))
)

(application-command "Find by Name" #'find-name)
