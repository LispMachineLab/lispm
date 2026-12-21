;;; test_headless.el --- NS runtime checks -*- lexical-binding: t; -*-
;; SPDX-License-Identifier: AGPL-3.0-or-later
(run-at-time 1 nil
 (lambda ()
   (condition-case err
       (progn
         (cl-assert (display-graphic-p))
         (cl-assert (null (frame-visible-p iv-app-control)))
         (iv-app-focus "org.lispm.probe")
         (let ((frame (gethash "org.lispm.probe" iv-app-frames)))
           (cl-assert (eq t (frame-visible-p frame)))
           (cl-assert (null (frame-visible-p iv-app-control)))
           (delete-frame frame t))
         (cl-assert (and (frame-live-p iv-app-control) (null (frame-visible-p iv-app-control))))
         (kill-emacs 0))
     (error (message "%S" err) (kill-emacs 1)))))
