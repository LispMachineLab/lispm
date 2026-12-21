;;; mirror.el --- Asynchronous frame metadata for LDS -*- lexical-binding: t; -*-
;; SPDX-License-Identifier: AGPL-3.0-or-later
;; No buffer text, file names, titles, or user actions cross this channel.
(require 'subr-x)
(defvar lispm-iv-mirror-process nil)
(defvar lispm-iv-mirror-timer nil)
(defvar lispm-iv-mirror-last nil)
(defvar lispm-iv-mirror-ack nil)
(defvar lispm-iv-mirror-failures 0)
(defvar lispm-iv-mirror-pending nil)
(defvar lispm-iv-mirror-script
  (expand-file-name "../ipc/mirror.py" (file-name-directory load-file-name)))

(defun lispm-iv-mirror-filter (process data)
  (when (eq process lispm-iv-mirror-process)
    (let ((line (concat (process-get process 'partial) data)))
      (cond
       ((> (length line) 96) (delete-process process))
       ((string-suffix-p "\n" line)
        (process-put process 'partial nil)
        (setq lispm-iv-mirror-ack (string-trim-right line)
              lispm-iv-mirror-pending nil))
       (t (process-put process 'partial line))))))

(defun lispm-iv-mirror-stop ()
  (when (timerp lispm-iv-mirror-timer) (cancel-timer lispm-iv-mirror-timer))
  (setq lispm-iv-mirror-timer nil)
  (when (process-live-p lispm-iv-mirror-process)
    (ignore-errors (process-send-eof lispm-iv-mirror-process)))
  (setq lispm-iv-mirror-process nil))

(defun lispm-iv-mirror-tick ()
  ;; One outstanding snapshot. Intermediate resize events need no replay.
  (condition-case nil
      (progn
        (unless (process-live-p lispm-iv-mirror-process)
          (when (>= lispm-iv-mirror-failures 4)
            (lispm-iv-mirror-stop)
            (error "LDS unavailable"))
          (setq lispm-iv-mirror-failures (1+ lispm-iv-mirror-failures)
                lispm-iv-mirror-last nil lispm-iv-mirror-pending nil
                lispm-iv-mirror-ack nil)
          (let ((default-directory (file-name-directory lispm-iv-mirror-script)))
            (setq lispm-iv-mirror-process
                  (make-process :name "lispm-lds" :noquery t :connection-type 'pipe
                                :command (list "python3" "-IB" lispm-iv-mirror-script)
                                :filter #'lispm-iv-mirror-filter :sentinel #'ignore
                                :stderr (get-buffer-create " *lispm-lds-log*")))))
        (if lispm-iv-mirror-pending
            (when (> (- (float-time) lispm-iv-mirror-pending) 10)
              (delete-process lispm-iv-mirror-process))
          (let ((size (list (max 16 (frame-pixel-width)) (max 16 (frame-pixel-height))
                            (max 1 (frame-char-width)) (max 1 (frame-char-height)))))
            (unless (equal size lispm-iv-mirror-last)
              (process-send-string lispm-iv-mirror-process
                                   (apply #'format "%d %d %d %d\n" size))
              (setq lispm-iv-mirror-last size
                    lispm-iv-mirror-pending (float-time))))))
    (error nil)))

(defun lispm-iv-mirror-start ()
  (unless lispm-iv-mirror-timer
    (setq lispm-iv-mirror-failures 0
          lispm-iv-mirror-timer (run-at-time 0 1 #'lispm-iv-mirror-tick))
    (add-hook 'kill-emacs-hook #'lispm-iv-mirror-stop)))
(provide 'lispm-iv-mirror)
