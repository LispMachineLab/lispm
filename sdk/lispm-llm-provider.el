;;; lispm-llm-provider.el --- Shared LLM backend config and async client -*- lexical-binding: t; -*-

;; Copyright (C) 2026  Ryan.K

;; Author: Ryan.K
;; URL: https://github.com/LispMachineLab/lispm-ui
;; SPDX-License-Identifier: AGPL-3.0-or-later

;; This file is not part of GNU Emacs.

;; This program is free software; you can redistribute it and/or modify
;; it under the terms of the GNU Affero General Public License as published
;; by the Free Software Foundation, either version 3 of the License, or
;; (at your option) any later version.

;; This program is distributed in the hope that it will be useful,
;; but WITHOUT ANY WARRANTY; without even the implied warranty of
;; MERCHANTABILITY or FITNESS FOR A PARTICULAR PURPOSE.  See the
;; GNU Affero General Public License for more details.

;; You should have received a copy of the GNU Affero General Public License
;; along with this program.  If not, see <https://www.gnu.org/licenses/>.

;;; Commentary:

;; Shared LLM provider resolution, async completion transport, and
;; configuration form for LispM applications.  Works in ordinary Emacs
;; without `lispm-desktop' or `lispm-agent', while seamlessly reusing
;; `lispm-agent' (`lispm-backends', `lispm-backend', `lispm-model',
;; `lispm-api') and `lispm-auth' (`lispm-secret-get-functions') when
;; present.

;;; Code:

(require 'auth-source)
(require 'cl-lib)
(require 'json)
(require 'seq)
(require 'subr-x)
(require 'url-parse)
(require 'lispm-ui-form)

(define-error 'lispm-llm-provider-error "LispM LLM provider error")

(declare-function lispm-backend-name "lispm-core" (&optional agent))
(declare-function lispm-backend "lispm-core" (name))
(declare-function lispm-api-request "lispm-api" (backend model effort system tools messages))
(declare-function lispm-model-setup-form "lispm-backend-form" ())
(declare-function lispm-backend-form "lispm-backend-form" (&optional name))

(defvar lispm-backends)
(defvar lispm-backend)
(defvar lispm-model)
(defvar lispm-effort)
(defvar lispm-api-function)
(defvar lispm-secret-get-functions)

(defcustom lispm-llm-provider-curl-program "curl"
  "Executable name or path of curl used for standalone async HTTP requests."
  :type 'string
  :group 'lispm-ui)

(defcustom lispm-llm-provider-timeout 30
  "Maximum seconds before a standalone async LLM HTTP request times out."
  :type 'integer
  :group 'lispm-ui)

(defvar lispm-llm-provider-request-function nil
  "Optional override for `lispm-llm-provider-complete'.
Called with plist (:system :user :model :temperature :max-tokens
:on-done :on-error).  May return a cancellable handle.")

(defconst lispm-llm-provider--default-backends
  '((openai :api openai :url "https://api.openai.com/v1" :model "gpt-4o-mini"
            :key openai)
    (anthropic :api anthropic :url "https://api.anthropic.com"
               :model "claude-3-5-haiku-latest" :key anthropic))
  "Fallback first-party backend table when `lispm-backends' is unbound.")

(defconst lispm-llm-provider--key-sources
  '((openai "OPENAI_API_KEY" "api.openai.com")
    (anthropic "ANTHROPIC_API_KEY" "api.anthropic.com"))
  "Built-in first-party API key sources: (KEY ENV-VAR HOST).")

;;; Backend & key resolution

(defun lispm-llm-provider--backends ()
  "Return the active backends alist (`lispm-backends' or defaults)."
  (if (boundp 'lispm-backends)
      lispm-backends
    lispm-llm-provider--default-backends))

(defun lispm-llm-provider--secret-get (id &optional silent)
  "Look up secret ID through `lispm-secret-get-functions' if available."
  (when (boundp 'lispm-secret-get-functions)
    (run-hook-with-args-until-success 'lispm-secret-get-functions id silent)))

(defun lispm-llm-provider--find-key (env-var host)
  "Find an API key from ENV-VAR or `auth-source' for HOST, or nil."
  (let ((env-val (and env-var (getenv env-var))))
    (if (and (stringp env-val) (not (string-empty-p env-val)))
        env-val
      (when-let* ((host host)
                  (found (car (auth-source-search :host host :max 1)))
                  (secret (plist-get found :secret)))
        (if (functionp secret) (funcall secret) secret)))))

(defun lispm-llm-provider--resolve-key (backend &optional silent)
  "Resolve API key for BACKEND plist, or nil if none/unavailable.
When SILENT is non-nil, avoid prompting for encrypted secrets."
  (let ((key (plist-get backend :key))
        (env-var (plist-get backend :key-env)))
    (cond
     (env-var
      (let ((val (getenv env-var)))
        (and (stringp val) (not (string-empty-p val)) val)))
     ((null key) nil)
     ((stringp key) (and (not (string-empty-p key)) key))
     ((assq key lispm-llm-provider--key-sources)
      (apply #'lispm-llm-provider--find-key
             (cdr (assq key lispm-llm-provider--key-sources))))
     ((eq key 'auth-source)
      (lispm-llm-provider--find-key
       nil (url-host (url-generic-parse-url (or (plist-get backend :url) "")))))
     ((and (consp key) (eq (car key) 'secret))
      (condition-case nil
          (let ((val (lispm-llm-provider--secret-get (cdr key) silent)))
            (and (stringp val) (not (string-empty-p val)) val))
        (error nil)))
     ((functionp key) (funcall key))
     (t nil))))

(defun lispm-llm-provider--backend-ready-p (backend)
  "Return non-nil if BACKEND has an API key available without prompting."
  (and (listp backend)
       (or (null (plist-get backend :key))
           (not (null (lispm-llm-provider--resolve-key backend t))))))

(defun lispm-llm-provider-backend-name ()
  "Return the active default backend symbol, or nil if unconfigured."
  (cond
   ((and (fboundp 'lispm-backend-name) (boundp 'lispm-backends))
    (lispm-backend-name))
   ((and (boundp 'lispm-backend) lispm-backend)
    lispm-backend)
   (t
    (car (seq-find (lambda (entry)
                     (and (plist-get (cdr entry) :key)
                          (lispm-llm-provider--backend-ready-p (cdr entry))))
                   (lispm-llm-provider--backends))))))

(defun lispm-llm-provider-backend (&optional name)
  "Return the backend plist for NAME (or the active default backend)."
  (let ((target (or name (lispm-llm-provider-backend-name))))
    (when target
      (if (fboundp 'lispm-backend)
          (lispm-backend target)
        (alist-get target (lispm-llm-provider--backends))))))

(defun lispm-llm-provider-model (&optional backend)
  "Return the effective default model string for BACKEND."
  (let ((b (or backend (lispm-llm-provider-backend))))
    (or (and (boundp 'lispm-model) lispm-model)
        (and b (plist-get b :model)))))

(defun lispm-llm-provider-configured-p ()
  "Return non-nil when a usable default LLM backend is configured."
  (and (lispm-llm-provider-backend-name)
       (lispm-llm-provider-backend)
       t))

(defun lispm-llm-provider-label ()
  "Return a concise label describing the active default LLM provider."
  (if (functionp lispm-llm-provider-request-function)
      "custom"
    (let* ((name (lispm-llm-provider-backend-name))
           (backend (and name (lispm-llm-provider-backend name)))
           (model (and backend (lispm-llm-provider-model backend))))
      (if (and name backend)
          (format "%s/%s" name (or model "default"))
        "unconfigured"))))

;;; Response extraction & standalone HTTP transport

(defun lispm-llm-provider--extract-lispm-text (message)
  "Extract concatenated text from a `lispm-api' Messages-shape MESSAGE."
  (let ((content (alist-get 'content message)))
    (cond
     ((stringp content) content)
     ((or (listp content) (vectorp content))
      (mapconcat
       (lambda (block)
         (if (and (consp block) (equal (alist-get 'type block) "text"))
             (or (alist-get 'text block) "")
           ""))
       (append content nil)
       ""))
     (t ""))))

(defun lispm-llm-provider--curl-config (headers)
  "Format HEADERS as curl stdin config so API keys stay off argv."
  (mapconcat
   (lambda (h)
     (format "header = \"%s\"\n"
             (replace-regexp-in-string "[\"\\\\]" "\\\\\\&" h)))
   headers ""))

(defun lispm-llm-provider--standalone-http (backend model system user temperature max-tokens on-done on-error)
  "Send a standalone async HTTP completion request to BACKEND for MODEL.
Passes SYSTEM, USER, TEMPERATURE, and MAX-TOKENS; invokes ON-DONE or ON-ERROR."
  (let* ((api (or (plist-get backend :api) 'openai))
         (key (lispm-llm-provider--resolve-key backend nil))
         (needs-key (not (null (plist-get backend :key))))
         (base-url (string-remove-suffix "/" (or (plist-get backend :url) ""))))
    (if (and needs-key (or (null key) (string-empty-p key)))
        (progn
          (funcall on-error "No API key available for configured backend")
          nil)
      (let* ((url (concat base-url (if (eq api 'anthropic) "/v1/messages" "/chat/completions")))
             (headers (append '("Content-Type: application/json")
                              (when key
                                (if (eq api 'anthropic)
                                    (list (format "x-api-key: %s" key)
                                          "anthropic-version: 2023-06-01")
                                  (list (format "Authorization: Bearer %s" key))))))
             (body-obj (if (eq api 'anthropic)
                           `((model . ,model)
                             (max_tokens . ,(or max-tokens 512))
                             (temperature . ,(or temperature 0))
                             (system . ,(or system ""))
                             (messages . [((role . "user") (content . ,(or user "")))]))
                         `((model . ,model)
                           (max_tokens . ,(or max-tokens 512))
                           (temperature . ,(or temperature 0))
                           (messages . [((role . "system") (content . ,(or system "")))
                                        ((role . "user") (content . ,(or user "")))]))))
             (payload-file (make-temp-file "lispm-llm-req-" nil ".json"))
             (out-buf (generate-new-buffer " *lispm-llm-provider*"))
             (proc nil))
        (let ((coding-system-for-write 'utf-8-unix))
          (with-temp-file payload-file
            (insert (json-serialize body-obj))))
        (setq proc
              (make-process
               :name "lispm-llm-provider"
               :buffer out-buf
               :command (list lispm-llm-provider-curl-program
                              "-sS" "--max-time"
                              (number-to-string (max 1 lispm-llm-provider-timeout))
                              "-X" "POST" url
                              "--config" "-"
                              "--data-binary" (concat "@" payload-file))
               :connection-type 'pipe
               :noquery t
               :sentinel
               (lambda (p _event)
                 (when (memq (process-status p) '(exit signal))
                   (let ((code (process-exit-status p))
                         (aborted (process-get p 'lispm-aborted))
                         (raw ""))
                     (unwind-protect
                         (when (buffer-live-p out-buf)
                           (with-current-buffer out-buf
                             (setq raw (buffer-string))))
                       (ignore-errors (delete-file payload-file))
                       (when (buffer-live-p out-buf)
                         (kill-buffer out-buf)))
                     (unless aborted
                       (if (/= code 0)
                           (funcall on-error (format "HTTP request failed (exit %d): %s"
                                                     code (string-trim raw)))
                         (condition-case err
                             (let* ((parsed (json-parse-string raw :object-type 'alist :array-type 'list))
                                    (api-err (alist-get 'error parsed)))
                               (if api-err
                                   (funcall on-error (or (alist-get 'message api-err)
                                                         (format "%S" api-err)))
                                 (let ((text (if (eq api 'anthropic)
                                                 (or (alist-get 'text (car (alist-get 'content parsed))) "")
                                               (or (alist-get 'content
                                                              (alist-get 'message
                                                                         (car (alist-get 'choices parsed))))
                                                   ""))))
                                   (funcall on-done text))))
                           (error
                            (funcall on-error (error-message-string err)))))))))))
        (process-send-string proc (lispm-llm-provider--curl-config headers))
        (process-send-eof proc)
        proc))))

;;; Public async API & configuration form

(defun lispm-llm-provider-cancel (handle)
  "Cancel an in-flight request HANDLE returned by `lispm-llm-provider-complete'."
  (cond
   ((processp handle)
    (when (process-live-p handle)
      (process-put handle 'lispm-aborted t)
      (delete-process handle)))
   ((timerp handle)
    (cancel-timer handle))
   ((functionp handle)
    (funcall handle))))

(cl-defun lispm-llm-provider-complete (&key system user model (temperature 0)
                                            (max-tokens 512) (effort "low")
                                            on-done on-error)
  "Send an async LLM completion request using the active default backend.
SYSTEM and USER are prompt strings; MODEL overrides the backend default.
Invokes ON-DONE with assistant text or ON-ERROR with an error string.
Returns a cancellable handle."
  (let ((done-cb (or on-done #'ignore))
        (err-cb (or on-error #'ignore)))
    (if (functionp lispm-llm-provider-request-function)
        (funcall lispm-llm-provider-request-function
                 (list :system system :user user :model model
                       :temperature temperature :max-tokens max-tokens
                       :on-done done-cb :on-error err-cb))
      (let* ((bname (lispm-llm-provider-backend-name))
             (backend (and bname (lispm-llm-provider-backend bname)))
             (eff-model (or model (and backend (lispm-llm-provider-model backend)))))
        (cond
         ((or (null bname) (null backend))
          (funcall err-cb "No default LLM backend configured. Click Configure Model to set one.")
          nil)
         ((and (fboundp 'lispm-api-request) (boundp 'lispm-api-function))
          (condition-case err
              (let* ((messages `(((role . "user")
                                  (content . [((type . "text") (text . ,(or user "")))]))))
                     (req (lispm-api-request backend eff-model
                                             (or effort (and (boundp 'lispm-effort) lispm-effort) "low")
                                             (or system "") nil messages)))
                (funcall lispm-api-function
                         backend (car req) (cdr req)
                         :on-delta #'ignore
                         :on-done (lambda (msg)
                                    (funcall done-cb (lispm-llm-provider--extract-lispm-text msg)))
                         :on-error (lambda (api-err)
                                     (funcall err-cb
                                              (or (and (listp api-err) (plist-get api-err :message))
                                                  (format "%S" api-err))))))
            (error
             (funcall err-cb (error-message-string err))
             nil)))
         (t
          (lispm-llm-provider--standalone-http
           backend eff-model system user temperature max-tokens done-cb err-cb)))))))

;;;###autoload
(defun lispm-llm-provider-configure (&optional on-saved)
  "Open a model backend configuration form, invoking ON-SAVED after saving.
Delegates to `lispm-model-setup-form' / `lispm-backend-form' when
`lispm-agent' is loaded; otherwise opens a standalone `lispm-ui-form'."
  (interactive)
  (cond
   ((fboundp 'lispm-model-setup-form)
    (pop-to-buffer (lispm-model-setup-form)))
   ((fboundp 'lispm-backend-form)
    (pop-to-buffer (lispm-backend-form (lispm-llm-provider-backend-name))))
   (t
    (let* ((cur-name (or (lispm-llm-provider-backend-name) 'custom))
           (cur (or (lispm-llm-provider-backend cur-name)
                    '(:api openai :url "https://api.openai.com/v1" :model "gpt-4o-mini"))))
      (lispm-ui-form
       "Configure LLM Model"
       `((name :type text :label "Backend Name" :value ,(symbol-name cur-name) :required t)
         (api :type popup :label "API Shape"
              :choices ((openai . "OpenAI-compatible") (anthropic . "Anthropic"))
              :value ,(or (plist-get cur :api) 'openai))
         (url :type text :label "Base URL" :value ,(or (plist-get cur :url) "") :required t)
         (model :type text :label "Model" :value ,(or (plist-get cur :model) "") :required t)
         (key :type password :label "API Key"
              :value ,(if (stringp (plist-get cur :key)) (plist-get cur :key) "")))
       :submit "Save"
       :on-submit
       (lambda (vals)
         (let* ((sym (intern (string-trim (or (alist-get 'name vals) "custom"))))
                (entry (list :api (or (alist-get 'api vals) 'openai)
                             :url (string-trim (or (alist-get 'url vals) ""))
                             :model (string-trim (or (alist-get 'model vals) ""))
                             :key (let ((k (string-trim (or (alist-get 'key vals) ""))))
                                    (if (string-empty-p k) nil k))))
                (existing (copy-alist (lispm-llm-provider--backends)))
                (updated (cons (cons sym entry) (assq-delete-all sym existing))))
           (customize-save-variable 'lispm-backends updated)
           (customize-save-variable 'lispm-backend sym)
           (when (functionp on-saved)
             (funcall on-saved)))))))))

(provide 'lispm-llm-provider)
;;; lispm-llm-provider.el ends here
