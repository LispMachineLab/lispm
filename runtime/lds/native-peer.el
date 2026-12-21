;;; native-peer.el --- Native LispM presentation adapter -*- lexical-binding: t; -*-
;; SPDX-License-Identifier: AGPL-3.0-or-later
(load (expand-file-name "peer.el" (file-name-directory load-file-name)) nil t)
(load (expand-file-name "frames.el" lds-dir) nil t)
(load (expand-file-name "session.el" lds-dir) nil t)

(defun iv-native-sync ()
  ;; Observe actual native frames. The original AppKit handles input, rendering,
  ;; context menus and resizing. No image buffers or input injection.
  (lds-send (list :method "native.sync" :frames (iv-frame-snapshot))))

(defun iv-native-start (role session-role)
  (iv-session-start session-role)
  (lds-start role #'iv-native-sync #'ignore .25))
