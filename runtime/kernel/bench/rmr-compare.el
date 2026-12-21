;;; compare.el --- Equivalent protocol-1 measurements -*- lexical-binding: t; -*-
;; SPDX-License-Identifier: AGPL-3.0-or-later
(require 'lispm-kernel)
(require 'json)
(defun measure-until (predicate)
  (let ((limit (+ 8 (float-time))))
    (while (and (not (funcall predicate)) (< (float-time) limit))
      (accept-process-output nil 0.001))
    (unless (funcall predicate) (error "No response"))))
(defun measure-ms (start) (* 1000.0 (- (float-time) start)))
(defun measure-run ()
  (let* ((started (float-time))
         (runtime (lispm-kernel-start (getenv "LISPM_KERNEL_PROGRAM")))
         (gc-cons-threshold 16000000)
         start startup deadline throughput heap ticks tick echoes timer saturation cpu idle)
    (unwind-protect
        (progn
          (measure-until (lambda () (lispm-kernel-runtime-hello runtime)))
          (setq startup (measure-ms started))
          (lispm-kernel-stats runtime (lambda (r) (setq heap (plist-get r :heap))))
          (measure-until (lambda () heap))
          (setq cpu (float-time (get-internal-run-time)))
          (sleep-for 0.25)
          (setq idle (- (float-time (get-internal-run-time)) cpu))
          (dotimes (i 30)
            (let ((sent (float-time)) got)
              (lispm-kernel-submit runtime 'echo i :on-result
                                   (lambda (kind v)
                                     (unless (and (eq kind 'success) (equal v i)) (error "Echo failed"))
                                     (push (measure-ms sent) echoes) (setq got t)))
              (measure-until (lambda () got))))
          (setq tick (float-time)
                timer (run-at-time 0.005 0.005
                                   (lambda () (push (measure-ms tick) ticks) (setq tick (float-time))))
                start (float-time))
          (let ((n 0))
            (dotimes (i 40)
              (lispm-kernel-submit runtime 'wait '(:milliseconds 12) :owner 1
                                   :on-result (lambda (k _) (when (eq k 'success) (cl-incf n)))))
            (measure-until (lambda () (= n 40)))
            (setq throughput (/ 40000.0 (measure-ms start))))
          (cancel-timer timer)
          (let ((n 0) (rejected 0))
            (dotimes (_ 80)
              (lispm-kernel-submit runtime 'wait '(:milliseconds 6) :owner 2
                                   :on-result (lambda (k _) (when (eq k 'rejected) (cl-incf rejected))
                                                (cl-incf n))))
            (measure-until (lambda () (= n 80)))
            (setq saturation rejected))
          ;; No explicit dispatch or other requests while this timer is armed.
          (setq start (float-time))
          (lispm-kernel-submit runtime 'wait '(:milliseconds 3000) :timeout 0.050
                               :on-result (lambda (kind _) (setq deadline (list kind (measure-ms start)))))
          (measure-until (lambda () deadline))
          (unless (eq (car deadline) 'timeout) (error "Unexpected deadline result"))
          (princ (json-encode
                  (list :startup_ms startup :heap_bytes heap :idle_client_cpu idle
                        :echo_ms (vconcat echoes) :jobs_s throughput :timer_ms (vconcat ticks)
                        :rejected saturation :timeout_ms (cadr deadline))))
          (terpri))
      (when timer (cancel-timer timer))
      (lispm-kernel-stop runtime))))
(dotimes (_ (string-to-number (or (getenv "LISPM_RMR_RUNS") "5"))) (measure-run))
