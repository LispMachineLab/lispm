;;;; Time Stamp — independent SBCL application
;; SPDX-License-Identifier: AGPL-3.0-or-later
(multiple-value-bind (second minute hour day month year) (get-decoded-time)
  (let ((stamp (format nil "~4,'0D-~2,'0D-~2,'0D ~2,'0D:~2,'0D:~2,'0D" year month day hour minute second)))
    (with-open-file (out "timestamps.txt" :direction :output :if-exists :append :if-does-not-exist :create)
      (format out "~A ~A~%" stamp (sb-ext:posix-getenv "LISPM_RECEIPT")))
    (format t "Recorded ~A~%" stamp)))
