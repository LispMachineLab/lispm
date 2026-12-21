;;; primary.el --- Optional separate editor runtime -*- lexical-binding: t; -*-
;; SPDX-License-Identifier: AGPL-3.0-or-later
(load (expand-file-name "native-peer.el" (file-name-directory load-file-name)) nil t)
(iv-native-start "primary" "editor")
