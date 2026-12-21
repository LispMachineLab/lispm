;;;; SPDX-License-Identifier: AGPL-3.0-or-later
(let ((n (parse-integer (second sb-ext:*posix-argv*))) (sum 0))
  (assert (<= 0 n 10000000))
  (loop for i from 1 to n do
    (incf sum i)
    (when (zerop (mod i (max 1 (ceiling n 10))))
      (format t "P ~d~%" i) (finish-output)))
  (format t "R ~d~%" sum))
