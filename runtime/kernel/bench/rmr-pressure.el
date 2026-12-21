;;; rmr-pressure.el --- Cost of a dispatch slice with pending work -*- lexical-binding: t; -*-
;; SPDX-License-Identifier: AGPL-3.0-or-later
(require 'lispm-kernel)
(require 'json)
(defun lispm-rmr-bench-pressure (n)
  "Measure 1000 explicitly driven empty dispatch slices with N real waits."
  (let* ((rt (lispm-kernel-start (getenv "LISPM_KERNEL_PROGRAM")))
         (limit (+ (float-time) 5)) stats ids samples)
    (unwind-protect
        (progn
          (dotimes (i n)
            (push (lispm-kernel-submit rt 'wait '(:milliseconds 10000)
                                       :owner (/ i 64) :timeout 30) ids))
          (lispm-kernel-stats rt (lambda (v) (setq stats v)))
          (while (and (not stats) (< (float-time) limit))
            (accept-process-output nil 0.002))
          (unless (eql (plist-get stats :requests) n) (error "Admission mismatch: %S" stats))
          (dotimes (_ 7)
            (garbage-collect)
            (let ((start (float-time)))
              (dotimes (_ 1000) (lispm-kernel-dispatch rt))
              (push (* 1000 (- (float-time) start)) samples)))
          (mapc (lambda (id) (lispm-kernel-cancel rt id)) ids)
          (princ (json-encode (list :pending n :ms_per_1000 (vconcat (reverse samples)))))
          (terpri))
      (lispm-kernel-stop rt))))
(mapc #'lispm-rmr-bench-pressure '(0 64 256))
