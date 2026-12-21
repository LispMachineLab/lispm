;;; init.el --- Private application runtime profile -*- lexical-binding: t; -*-
;; SPDX-License-Identifier: AGPL-3.0-or-later
;; The launcher loads app-host.el after initialization so errors reach stderr.
(setq inhibit-startup-echo-area-message (user-login-name))
