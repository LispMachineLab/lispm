;;; export.el --- Export the original LispM desktop as retained layers -*- lexical-binding: t; -*-
;; SPDX-License-Identifier: AGPL-3.0-or-later
(require 'cl-lib)
(require 'json)
(require 'lispm-desktop-surface)

(defun lispm-lds-scene (width height &optional picture origin)
  "Use the active Lisp renderer, layout, hit regions and navigation order.
No arbitrary editor buffer text or executable commands are exported."
  (with-current-buffer (lispm-desktop-buffer)
    (let ((lispm-desktop--hits nil)
          (lispm-desktop--selected nil)
          (marker "<!--LDS-icon-->")
          layers svg)
      ;; Capture both states during one layout pass. Outside this dynamic
      ;; scope the original renderer is untouched.
      (cl-letf (((symbol-function 'lispm-desktop--draw-icon)
                 (lambda (spec x y _selected &rest metrics)
                   (push (list spec x y metrics) layers)
                   marker)))
        (setq svg (lispm-desktop--svg width height picture origin)))
      (unless layers
        (setq svg (concat (substring svg 0 -6) marker "</svg>")))
      (let* ((keys (mapcar #'car (lispm-desktop--items)))
             (order (mapcar #'car (reverse lispm-desktop--hits)))
             (icons (vconcat
                     (cl-mapcar
                      (pcase-lambda (hit `(,spec ,x ,y ,metrics))
                        (vector (symbol-name (car hit)) (vconcat (cdr hit))
                                (apply #'lispm-desktop--draw-icon spec x y nil metrics)
                                (apply #'lispm-desktop--draw-icon spec x y t metrics)))
                      (reverse lispm-desktop--hits) (reverse layers))))
             (body (apply #'concat (make-list (max 1 (length layers)) marker)))
             (start (string-search body svg))
             (keys (seq-filter (lambda (key) (memq key order)) keys)))
        (unless start (error "Unsupported desktop drawing order"))
        (list :width width :height height :base picture :prefix (substring svg 0 start)
              :suffix (substring svg (+ start (length body))) :icons icons
              :steps (vconcat
                      (mapcar (lambda (key)
                                (let ((at (seq-position keys key)))
                                  (vconcat (mapcar (lambda (step)
                                                    (if keys (symbol-name (nth (lispm-ui-modal-cycle at step (length keys)) keys)) nil))
                                                  '(1 -1)))))
                              (cons nil order))))))))

(defun lispm-lds-capture (&optional target)
  (let* ((buffer (lispm-desktop-buffer))
         (win (or target (get-buffer-window buffer t))))
    (when (and win (window-live-p win))
      (with-selected-window win
        (let* ((w (window-body-width win t)) (h (1- (window-body-height win t)))
               (pos (window-inside-pixel-edges win))
               (in-use (lispm-desktop--picture-in-use))
               (lispm-desktop--picture-position (cdr in-use))
               (pic (and in-use (lispm-desktop--picture-file w h (car in-use)))))
          (lispm-lds-scene w h pic (cons (car pos) (cadr pos))))))))
(provide 'lispm-lds-export)
