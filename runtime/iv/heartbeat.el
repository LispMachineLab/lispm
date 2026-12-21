;;; heartbeat.el --- Event loop liveness -*- lexical-binding: t; -*-
;; SPDX-License-Identifier: AGPL-3.0-or-later
(when-let* ((path (getenv "LISPM_IV_PULSE")))
  (setenv "LISPM_IV_PULSE" nil)
  (let (timer)
    (setq timer
          (run-at-time
           0 5
           (lambda ()
             (condition-case err
                 (set-file-times path)
               (file-error
                (cancel-timer timer)
                (message "LispM watchdog unavailable %s" err))))))))

;; The compatibility desktop remains authoritative, including on failure.
(when (and (getenv "LISPM_IV_ROOT") (not (equal (getenv "LISPM_LDS") "0")))
  (condition-case err
      (progn
        (load (expand-file-name "mirror.el" (file-name-directory load-file-name)) nil t)
        (lispm-iv-mirror-start))
    (error (message "LDS mirror unavailable: %s" (error-message-string err)))))
