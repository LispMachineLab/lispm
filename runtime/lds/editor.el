;;; editor.el --- Owner of LispM commands and display data -*- lexical-binding: t; -*-
;; SPDX-License-Identifier: AGPL-3.0-or-later
(load (expand-file-name "windows.el" (file-name-directory load-file-name)) nil t)
(load (expand-file-name "peer.el" (file-name-directory load-file-name)) nil t)
(load (expand-file-name "export.el" lds-dir) nil t)

(lds-start "editor" #'lds-windows-update #'lds-windows-receive .08)
(when (getenv "LISPM_SHARED_APPS") (load (expand-file-name "app-client.el" lds-dir) nil t))

(load (expand-file-name "session.el" lds-dir) nil t)
(iv-session-start "editor")
(when (getenv "LISPM_SERVICE_DESKTOP")
  (with-eval-after-load 'lispm-desktop-settings
    (advice-add 'lispm-desktop-settings-show :override
                (lambda (&optional panel)
                  (if (eq panel 'apps) (iv-app-manager) (iv-system-settings))))
    (advice-add 'lispm-desktop-settings-show-category :override
                (lambda (category)
                  (iv-application-open (concat "org.lispm." (symbol-name category)))))
    (advice-add 'lispm-desktop-settings--save :override
                (lambda (&rest _) (user-error "Use the shared System Settings panel")))))
