;;; main.el --- TextEdit -*- lexical-binding: t; -*-
;; SPDX-License-Identifier: AGPL-3.0-or-later
(require 'esl)
(esl-present (esl-session) (car lispm-lapp-arguments))
