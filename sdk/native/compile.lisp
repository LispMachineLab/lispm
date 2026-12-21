;;;; SPDX-License-Identifier: AGPL-3.0-or-later
(dolist (file '("appkit.lisp" "lsi.lisp" "sdk.lisp" "main.lisp"))
  (multiple-value-bind (fasl warnings failed) (compile-file file :verbose nil :print nil)
    (declare (ignore warnings))
    (when failed (error "Compilation failed for ~a" file))
    (load fasl)))
(assert (equal lispm.sdk::*identifier* (sb-ext:posix-getenv "LISPM_APPLICATION_ID")))
(assert (gethash lispm.sdk::*interface* lispm.sdk::*definitions*))
