;;; lispm-desktop-lapp.el --- Optional local application bundles -*- lexical-binding: t; -*-
;; SPDX-License-Identifier: AGPL-3.0-or-later
(require 'cl-lib)
(require 'json)
(require 'filenotify)
(require 'lispm-desktop-apps)
(declare-function lispm-kernel-desktop-runtime "lispm-kernel-desktop")
(declare-function lispm-kernel-feature-p "lispm-kernel")
(declare-function lispm-kernel-submit "lispm-kernel")
(declare-function lispm-kernel-cancel "lispm-kernel")
(defconst lispm-lapp--tool
  (expand-file-name "../../runtime/launch/lapp.py"
                    (file-name-directory (or load-file-name buffer-file-name))))
(defvar lispm-lapp--apps nil)
(defvar lispm-lapp--instances (make-hash-table :test #'equal))
(defvar lispm-lapp--watch nil)
(defvar lispm-lapp--timer nil)
(defvar lispm-lapp--epoch 0)
(defvar lispm-lapp--owner 2000000)
(defvar lispm-lapp--jobs 0)
(defvar lispm-lapp-last-error nil)
(defvar lispm-lapp-id nil "Application ID during a trusted Elisp launch.")
(defvar lispm-lapp-arguments nil "Arguments to the current launch.")
(defvar lispm-lapp-support nil "Private data directory for the current launch.")

(defun lispm-lapp--root ()
  (expand-file-name "Applications" (or (getenv "LISPM_APP_HOME") "~/.lispm/user")))

(defun lispm-lapp--error (value)
  (setq lispm-lapp-last-error value)
  (message "LispM Launch Services — %s" value))

(defun lispm-lapp--request (op argument callback)
  "Run one local metadata operation outside Emacs, bounding output and duration."
  (let ((default-directory (file-name-directory lispm-lapp--tool))
        (buffer (generate-new-buffer " *LispM Launch Services*"))
        (python (executable-find "python3")) timer reason)
    (unless (and python (file-readable-p lispm-lapp--tool) (< lispm-lapp--jobs 8))
      (kill-buffer buffer)
      (user-error "Launch Services unavailable or busy (requires Python 3)"))
    (condition-case err
        (let ((p (make-process
                  :name "lispm-launch" :buffer buffer :coding 'utf-8-unix
                  :connection-type 'pipe :noquery t
                  :command (append (list python "-I" lispm-lapp--tool op)
                                   (and argument (list "--" argument)))
                  :filter (lambda (proc text)
                            (with-current-buffer buffer
                              (if (> (+ (buffer-size) (length text)) 2097152)
                                  (progn (setq reason "Response exceeds 2 MiB") (delete-process proc))
                                (insert text))))
                  :sentinel
                  (lambda (proc _)
                    (when (and (memq (process-status proc) '(exit signal)) (buffer-live-p buffer))
                      (cl-decf lispm-lapp--jobs)
                      (when timer (cancel-timer timer))
                      (unwind-protect
                          (condition-case problem
                              (let ((row (unless reason
                                           (with-current-buffer buffer
                                             (goto-char (point-min))
                                             (json-parse-buffer :object-type 'plist :array-type 'list)))))
                                (if (or reason (/= 0 (process-exit-status proc)) (plist-get row :error))
                                    (lispm-lapp--error (or reason (plist-get row :message) "Process failed"))
                                  (funcall callback row)))
                            (error (lispm-lapp--error (error-message-string problem))))
                        (kill-buffer buffer)))))))
          (cl-incf lispm-lapp--jobs)
          (setq timer (run-at-time 60 nil (lambda ()
                                            (when (process-live-p p)
                                              (setq reason "Operation timed out")
                                              (delete-process p)))))
          p)
      (error (kill-buffer buffer) (signal (car err) (cdr err))))))

(defun lispm-lapp--key (id) (intern (concat "lapp." id)))
(defun lispm-lapp--index (row)
  (let ((apps (plist-get row :apps)))
    (dolist (old lispm-lapp--apps)
      (unless (cl-find (plist-get old :id) apps :key (lambda (a) (plist-get a :id)) :test #'equal)
        (lispm-desktop-remove-app (lispm-lapp--key (plist-get old :id)))))
    (dolist (app apps)
      (let ((id (plist-get app :id)))
        (unless (member app lispm-lapp--apps)
          (lispm-desktop-define-app
           (lispm-lapp--key id) :name (plist-get app :name)
           :icon "software-update" :folder "software-update-32"
           :running (lambda () (gethash id lispm-lapp--instances))
           :activate (lambda () (lispm-lapp-open id))))))
    (setq lispm-lapp--apps apps)
    (when (plist-get row :errors) (lispm-lapp--error (plist-get row :errors)))))

(defun lispm-lapp-refresh ()
  "Rebuild the Applications index without loading bundle code."
  (interactive)
  (let ((epoch (cl-incf lispm-lapp--epoch)))
    (lispm-lapp--request "discover" nil
                         (lambda (row) (when (= epoch lispm-lapp--epoch) (lispm-lapp--index row))))))

(defun lispm-lapp--changed (_)
  (when lispm-lapp--timer (cancel-timer lispm-lapp--timer))
  (setq lispm-lapp--timer (run-at-time 0.25 nil #'lispm-lapp-refresh)))

(defun lispm-lapp-setup ()
  "Watch only the local Applications directory. Never auto-launch an app."
  (when (and (file-readable-p lispm-lapp--tool) (executable-find "python3"))
    (condition-case err
        (progn
          (make-directory (lispm-lapp--root) t)
          (unless (and lispm-lapp--watch (file-notify-valid-p lispm-lapp--watch))
            (setq lispm-lapp--watch
                  (file-notify-add-watch (lispm-lapp--root) '(change) #'lispm-lapp--changed))))
      (error (lispm-lapp--error (error-message-string err))))
    (lispm-lapp-refresh)))

(defun lispm-lapp--choose ()
  (completing-read "Application ID: " (mapcar (lambda (app) (plist-get app :id))
                                               lispm-lapp--apps) nil t))

(defun lispm-lapp-manage (op target)
  "Perform OP on local bundle directory or application ID TARGET."
  (interactive
   (let ((choice (completing-read "Bundle action: "
                                  '("install" "validate" "update" "uninstall" "rollback" "repair" "status") nil t)))
     (list choice (cond ((member choice '("install" "update" "validate"))
                         (directory-file-name (read-directory-name "Local .lapp directory: " nil nil t)))
                        ((equal choice "repair") nil)
                        ((equal choice "rollback") (read-string "Application ID: "))
                        (t (lispm-lapp--choose))))))
  (when (and (equal op "uninstall") (gethash target lispm-lapp--instances))
    (user-error "Close this application first"))
  (when (and target (file-remote-p target)) (user-error "Only local applications are supported"))
  (when (and (member op '("update" "uninstall" "rollback"))
             (not (yes-or-no-p (format "%s %s? " op target)))) (user-error "Cancelled"))
  (lispm-lapp--request
   op target (lambda (row)
               (if (member op '("status" "validate"))
                   (message "LispM %s — %S" op row)
                 (lispm-lapp-refresh)
                 (message "LispM %s finished" op)))))

(defun lispm-lapp--runtime ()
  (let ((rt (and (fboundp 'lispm-kernel-desktop-runtime) (lispm-kernel-desktop-runtime))))
    (unless (and rt (lispm-kernel-feature-p rt :rmr-v3)) (user-error "RMR v3 is not ready"))
    rt))

(cl-defun lispm-lapp-submit (id job input callback &key dependencies parent (timeout 60) (priority 0))
  "Submit JOB for an active application ID. Return its native request ID."
  (let* ((app (or (gethash id lispm-lapp--instances) (error "Inactive application")))
         (rt (lispm-lapp--runtime)) request)
    (when (and (plist-get app :tasks) (not (eq rt (plist-get app :rt))))
      (error "Kernel changed, reopen application"))
    (setf (plist-get app :rt) rt)
    (setq request
          (lispm-kernel-submit
           rt job input :owner (plist-get app :owner) :application id
           :workload (intern (concat ":" (plist-get app :workload)))
           :cost (plist-get app :cost) :priority priority :timeout timeout
           :dependencies dependencies :parent parent
           :on-result
           (lambda (kind value)
             (unless (eq kind 'chunk)
               (setf (plist-get app :tasks) (delq request (plist-get app :tasks))))
             (when (eq app (gethash id lispm-lapp--instances))
               (funcall callback kind value)))))
    (push request (plist-get app :tasks))
    request))

(defun lispm-lapp-close (id &optional detaching)
  "Cancel the owned work of ID. Elisp can bind a buffer with lispm-lapp-attach."
  (interactive (list (completing-read "Close: " (hash-table-keys lispm-lapp--instances) nil t)))
  (when-let* ((app (gethash id lispm-lapp--instances)))
    (remhash id lispm-lapp--instances)
    (dolist (request (plist-get app :tasks))
      (condition-case err (lispm-kernel-cancel (plist-get app :rt) request)
        (error (lispm-lapp--error (error-message-string err)))))
    (when-let* ((buf (plist-get app :buffer)) ((buffer-live-p buf)))
      (unless detaching (kill-buffer buf)))))

(defun lispm-lapp-attach ()
  "Attach the current buffer to the launching application."
  (let* ((id lispm-lapp-id) (app (gethash id lispm-lapp--instances)))
    (unless app (error "No launching application"))
    (setf (plist-get app :buffer) (current-buffer))
    (add-hook 'kill-buffer-hook (lambda ()
                                  (when (eq app (gethash id lispm-lapp--instances))
                                    (lispm-lapp-close id t))) nil t)))

(defun lispm-lapp--launch (row args)
  (let* ((id (plist-get row :id))
         (kind (plist-get row :runtime))
         (app (append (list :owner (cl-incf lispm-lapp--owner) :tasks nil :rt nil :buffer nil) row))
         (default-directory (file-name-as-directory (plist-get row :support))))
    (when (gethash id lispm-lapp--instances) (user-error "Already running"))
    (puthash id app lispm-lapp--instances)
    (condition-case err
        (if (member kind '("elisp" "hybrid"))
            (let ((lispm-lapp-id id) (lispm-lapp-arguments args) (lispm-lapp-support default-directory))
              (load (expand-file-name (plist-get row :entry) (plist-get row :path)) nil t t))
          (lispm-lapp-submit
           id 'exec (list :program (executable-find "python3")
                          :args (append (list "-I" lispm-lapp--tool "run" id (plist-get row :digest)) args)
                          :cwd default-directory :combine-error t)
           (lambda (k value)
             (if (eq k 'chunk)
                 (message "%s — %s" id (truncate-string-to-width value 512))
               (remhash id lispm-lapp--instances)
               (unless (and (eq k 'success) (eql (plist-get value :exit) 0))
                 (lispm-lapp--error (list id k value)))))
           :timeout nil))
      ((error quit) (lispm-lapp-close id) (signal (car err) (cdr err))))))

(defun lispm-lapp-open (id &optional args)
  "Validate ID and ask the user before running code with their full rights."
  (interactive (list (lispm-lapp--choose)))
  (let ((app (gethash id lispm-lapp--instances)))
    (cond ((and app (buffer-live-p (plist-get app :buffer))) (pop-to-buffer (plist-get app :buffer)))
          (app (message "%s is already running" id))
          (t (lispm-lapp--request
              "prepare" id
              (lambda (row)
                (run-at-time
                 0 nil
                 (lambda ()
                   (when (yes-or-no-p
                          (format "Run %s %s (%s) from %s with your full rights? Requests %S. "
                                  id (plist-get row :version) (plist-get row :runtime)
                                  (plist-get row :path) (plist-get row :capabilities)))
                     (lispm-lapp--request
                      "prepare" id
                      (lambda (fresh)
                        (unless (and (equal (plist-get row :digest) (plist-get fresh :digest))
                                     (equal (plist-get row :path) (plist-get fresh :path)))
                          (error "Bundle changed during authorization"))
                        (lispm-lapp--launch fresh args))))))))))))

(defun lispm-lapp-open-file (path)
  "Choose a local application declaring support for PATH's extension."
  (interactive "fLocal document: ")
  (when (file-remote-p path) (user-error "Local files only"))
  (let ((ids (cl-loop for app in lispm-lapp--apps
                      when (member (downcase (or (file-name-extension path) ""))
                                   (plist-get app :extensions))
                      collect (plist-get app :id))))
    (unless ids (user-error "No application declares this extension"))
    (lispm-lapp-open (completing-read "Open with: " ids nil t) (list (expand-file-name path)))))

(defun lispm-lapp-finder (path)
  "Open an installed bundle, or offer installation from Finder."
  (when (and (not (file-remote-p path)) (string-suffix-p ".lapp" (directory-file-name path)))
    (let ((row (cl-find (directory-file-name path) lispm-lapp--apps
                        :key (lambda (a) (plist-get a :path)) :test #'equal)))
      (cond (row (lispm-lapp-open (plist-get row :id)) t)
            ((yes-or-no-p "Install this local .lapp? (No opens the directory.) ")
             (lispm-lapp-manage "install" path) t)))))

(with-eval-after-load 'lispm-finder
  (add-hook 'lispm-finder-open-directory-functions #'lispm-lapp-finder))

(provide 'lispm-desktop-lapp)
;;; lispm-desktop-lapp.el ends here
