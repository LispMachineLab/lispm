;;; graph.el --- Matched dependency chain benchmark -*- lexical-binding: t; -*-
;; SPDX-License-Identifier: AGPL-3.0-or-later
(require 'lispm-kernel-rmr)
(defun graph-await (pred)
  (let ((end (+ 8 (float-time))))
    (while (and (< (float-time) end) (not (funcall pred)))
      (accept-process-output nil 0.001))
    (unless (funcall pred) (error "Incomplete chain"))))
(let* ((bin (getenv "LISPM_KERNEL_PROGRAM"))
       (native (getenv "NATIVE"))
       (rt (and native (lispm-kernel-start bin))))
  (unwind-protect
      (progn
        (if native
            (graph-await (lambda () (lispm-kernel-feature-p rt :rmr-v2)))
          (lispm-rmr-register 'chain bin))
        (dotimes (round 21)
          (let ((start (float-time)) (n 0) last)
            (dotimes (j 48)
              (let ((i j))
                (setq last
                      (funcall (if native #'lispm-kernel-submit #'lispm-rmr-submit)
                               (or rt 'chain) 'echo i :dependencies (and last (list last))
                               :timeout 5 :on-result
                               (lambda (k v)
                                 (when (and (eq k 'success) (eql i v) (= n v)) (cl-incf n)))))))
            (graph-await (lambda () (= n 48)))
            (when (> round 0)
              (princ (json-encode (list :variant (if native "phase2" "phase1")
                                         :chain_ms (* 1000 (- (float-time) start)))))
              (terpri)))))
    (if native (lispm-kernel-stop rt) (lispm-rmr-shutdown 'chain t))))
