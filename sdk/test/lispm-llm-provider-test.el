;;; lispm-llm-provider-test.el --- Tests for lispm-llm-provider -*- lexical-binding: t; -*-

;; Copyright (C) 2026  Ryan.K
;; SPDX-License-Identifier: AGPL-3.0-or-later

;;; Commentary:

;; ERT tests for `lispm-llm-provider'.

;;; Code:

(require 'ert)
(require 'lispm-llm-provider)

(defvar lispm-backends)
(defvar lispm-backend)
(defvar lispm-model)

(ert-deftest lispm-llm-provider-resolves-default-backend-and-model ()
  (let ((lispm-llm-provider-request-function nil)
        (lispm-backends '((demo :api openai :url "http://localhost:11434/v1"
                                :model "qwen3" :key "secret-key")))
        (lispm-backend 'demo)
        (lispm-model nil))
    (should (lispm-llm-provider-configured-p))
    (should (eq 'demo (lispm-llm-provider-backend-name)))
    (should (equal "qwen3" (lispm-llm-provider-model)))
    (should (equal "demo/qwen3" (lispm-llm-provider-label)))))

(ert-deftest lispm-llm-provider-unconfigured-reports-error ()
  (let ((lispm-llm-provider-request-function nil)
        (lispm-backends nil)
        (lispm-backend nil)
        (lispm-model nil)
        (got-error nil))
    (should-not (lispm-llm-provider-configured-p))
    (should (equal "unconfigured" (lispm-llm-provider-label)))
    (lispm-llm-provider-complete
     :system "sys" :user "hello"
     :on-error (lambda (msg) (setq got-error msg)))
    (should (stringp got-error))
    (should (string-match-p "No default LLM backend" got-error))))

(ert-deftest lispm-llm-provider-request-function-override ()
  (let* ((seen nil)
         (got nil)
         (lispm-llm-provider-request-function
          (lambda (req)
            (setq seen req)
            (funcall (plist-get req :on-done) "(ok)")
            nil)))
    (should (equal "custom" (lispm-llm-provider-label)))
    (lispm-llm-provider-complete
     :system "proofread" :user "Hello." :temperature 0
     :on-done (lambda (txt) (setq got txt)))
    (should (equal "proofread" (plist-get seen :system)))
    (should (equal "Hello." (plist-get seen :user)))
    (should (equal "(ok)" got))))

(ert-deftest lispm-llm-provider-extracts-messages-shape-text ()
  (let ((msg '((content . (((type . "thinking") (thinking . "hmm"))
                           ((type . "text") (text . "(ok)")))))))
    (should (equal "(ok)" (lispm-llm-provider--extract-lispm-text msg)))))

(provide 'lispm-llm-provider-test)
;;; lispm-llm-provider-test.el ends here
