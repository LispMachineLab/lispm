;;; test_integration.el --- Original Emacs / IV regression -*- lexical-binding: t; -*-
;; SPDX-License-Identifier: AGPL-3.0-or-later
(require 'ert)
(require 'subr-x)
(require 'lispm-kernel-exec)
(defconst iv-root (expand-file-name "../.." (file-name-directory load-file-name)))
(load (expand-file-name "runtime/iv/mirror.el" iv-root) nil t)
(defun iv-wait (pred)
  (let ((end (+ 12 (float-time))))
    (while (and (not (funcall pred)) (< (float-time) end))
      (accept-process-output nil .01))
    (should (funcall pred))))

(ert-deftest iv-mirror-restart ()
  (unwind-protect
      (progn
        (let ((process-environment (copy-sequence process-environment)))
          (setenv "LISPM_IV_ROOT" iv-root)
          (setenv "LISPM_LDS" nil)
          (load (expand-file-name "runtime/iv/heartbeat.el" iv-root) nil t))
        (iv-wait (lambda () lispm-iv-mirror-ack))
        (let ((old lispm-iv-mirror-process))
          (should (string-prefix-p "frame " lispm-iv-mirror-ack))
          (delete-process old)
          (iv-wait (lambda () (and (not (eq old lispm-iv-mirror-process))
                                   lispm-iv-mirror-ack)))
          (should (process-live-p lispm-iv-mirror-process))))
    (lispm-iv-mirror-stop)))

(ert-deftest iv-managed-exec ()
  (let* ((rt (lispm-kernel-start (expand-file-name "runtime/kernel/build/lispm-kernel" iv-root)))
         (lispm-kernel-exec-runtime-function (lambda (&rest _) rt))
         rows status)
    (unwind-protect
        (progn
          (iv-wait (lambda () (lispm-kernel-runtime-hello rt)))
          (lispm-kernel-exec "sleep" '("0.5") (lambda (exit &rest _) (setq status exit)))
          (lispm-kernel-tasks rt (lambda (tasks) (setq rows tasks)))
          (iv-wait (lambda () rows))
          (should (equal "org.lispm.tools" (plist-get (car rows) :application)))
          (should (eq :io (plist-get (car rows) :workload)))
          (iv-wait (lambda () status))
          (should (equal 0 status)))
      (lispm-kernel-stop rt))))

(ert-deftest iv-legacy-wire ()
  (cl-letf (((symbol-function 'lispm-kernel-feature-p) (lambda (&rest _) nil))
            ((symbol-function 'lispm-kernel-submit) #'list))
    (should (equal (lispm-kernel-submit-workload 'rt "org.lispm.tools" :compute
                                                 'exec nil :owner 5)
                   '(rt exec nil :owner 5)))))
