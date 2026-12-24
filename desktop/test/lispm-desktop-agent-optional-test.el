;;; lispm-desktop-agent-optional-test.el --- Tests for optional native agent in Desktop -*- lexical-binding: t; -*-

;; Copyright (C) 2026  Ryan.K
;; SPDX-License-Identifier: AGPL-3.0-or-later

;;; Commentary:

;; Verifies that `lispm-desktop' treats the built-in `lispm-agent' layer
;; as an optional, toggleable harness rather than an unconditional core.

;;; Code:

(require 'ert)
(require 'cl-lib)
(require 'lispm-desktop-deps)
(cl-letf (((symbol-function 'lispm-desktop-deps--requirements) #'ignore))
  (require 'lispm-desktop))

(ert-deftest lispm-desktop-agent-optional-default-enabled ()
  "Built-in `lispm-agent' is enabled by default for backwards compatibility."
  (let ((lispm-desktop-enable-agent t))
    (should (lispm-desktop-agent-enabled-p))))

(ert-deftest lispm-desktop-agent-optional-disabled-skips-setup ()
  "Disabling `lispm-desktop-enable-agent' skips native agent and characters setup."
  (let ((lispm-desktop-enable-agent nil)
        (agent-called nil)
        (chars-called nil)
        (console-errors nil))
    (cl-letf (((symbol-function 'lispm-desktop-setup-lispm)
               (lambda () (setq agent-called t)))
              ((symbol-function 'lispm-desktop-setup-characters)
               (lambda () (setq chars-called t)))
              ((symbol-function 'lispm-desktop-console-error)
               (lambda (&rest args) (push args console-errors))))
      (should-not (lispm-desktop-agent-enabled-p))
      (lispm-desktop--setup-native-agent)
      (should-not agent-called)
      (should-not chars-called)
      (should (null console-errors)))))

(ert-deftest lispm-desktop-agent-optional-enabled-runs-setup ()
  "Enabling `lispm-desktop-enable-agent' runs both agent and characters setup."
  (let ((lispm-desktop-enable-agent t)
        (order nil))
    (cl-letf (((symbol-function 'lispm-desktop-setup-lispm)
               (lambda () (push 'agent order)))
              ((symbol-function 'lispm-desktop-setup-characters)
               (lambda () (push 'characters order))))
      (lispm-desktop--setup-native-agent)
      (should (equal (nreverse order) '(agent characters))))))

(provide 'lispm-desktop-agent-optional-test)
;;; lispm-desktop-agent-optional-test.el ends here
