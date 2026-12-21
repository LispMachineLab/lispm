;;; isolated.el --- User-requested dedicated TextEdit -*- lexical-binding: t; -*-
;; SPDX-License-Identifier: AGPL-3.0-or-later
(require 'lispm-desktop-lapp)
(add-to-list 'load-path (file-name-directory load-file-name))
(load (expand-file-name "../native-peer.el" (file-name-directory load-file-name)) nil t)
(iv-native-start "textedit" "textedit")
(setq frame-title-format "TextEdit")
(lispm-lapp-open "org.lispm.textedit")
