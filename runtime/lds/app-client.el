;;; app-client.el --- Nonblocking retained application launch -*- lexical-binding: t; -*-
;; SPDX-License-Identifier: AGPL-3.0-or-later
(defvar iv-app-call nil)
(defvar iv-app-installed nil)
(defvar iv-app-running nil)
(defun iv-app-catalog (snapshot)
  (setq iv-app-installed (append (plist-get snapshot :installed) nil)
        iv-app-running (append (plist-get snapshot :running) nil)))
(defun iv-app-menu (original)
  (let ((local (funcall original)))
    (dolist (id iv-app-running local)
      (let ((entry (assq (if (equal id "org.lispm.stickies") 'stickies
                           (intern-soft (concat "lapp." id))) lispm-desktop-apps)))
        (when entry (cl-pushnew entry local))))))
(defun iv-app-request (op id &optional args)
  (when (process-live-p iv-app-call) (user-error "Application handoff busy"))
  (let* ((default-directory lds-dir)
         (data (json-serialize (list :op op :id id :args (vconcat args))))
         (buf (generate-new-buffer " *Application handoff*")))
    (setq iv-app-call
          (make-process :name "Application handoff" :buffer buf :connection-type 'pipe
           :command (list "python3" "-IB" (expand-file-name "link.py" lds-dir) "invoke" lds-endpoint)
           :coding 'utf-8-unix :noquery t
           :sentinel (lambda (proc _)
                       (unless (process-live-p proc)
                         (unwind-protect
                             (condition-case nil
                                 (let ((result (json-parse-string (with-current-buffer buf (buffer-string))
                                                                  :object-type 'plist)))
                                   (message "%s" (cond ((plist-member result :running) (plist-get result :running))
                                                       ((eq t (plist-get result :unknown)) "Application outcome unknown; check host before retrying")
                                                       ((eq t (plist-get result :accepted)) "Sent to application host")
                                                       (t "Application handoff refused"))))
                               (error (message "Application outcome unknown. Check host before retrying.")))
                           (kill-buffer buf))))))
    (process-send-string iv-app-call (concat data "\n"))
    (run-at-time 6 nil (lambda (p) (when (process-live-p p) (delete-process p))) iv-app-call)))
(defun iv-application-open (id &optional args)
  (interactive (list (completing-read "Application: "
                       (append '("org.lispm.stickies" "org.lispm.chooser" "org.lispm.settings-apps")
                               iv-app-installed
                               (mapcar (lambda (r) (plist-get r :id))
                                       (bound-and-true-p lispm-lapp--apps))))))
  (iv-app-request "open" id args))
(defun iv-application-close (id)
  (interactive "sClose application ID: ")
  (iv-app-request "close" id))
(defun iv-applications ()
  (interactive) (iv-app-request "list" "org.lispm.applications"))
(when (equal lds-role "editor")
  (with-eval-after-load 'lispm-desktop-apps
    (advice-add 'lispm-desktop-apps--running :around #'iv-app-menu))
  (with-eval-after-load 'lispm-desktop-lapp
    (advice-add 'lispm-lapp-open :override #'iv-application-open)
    (advice-add 'lispm-lapp-close :override #'iv-application-close))
  (with-eval-after-load 'lispm-desktop-app-stickies
    (advice-add 'lispm-desktop-app-stickies-open :override
                (lambda () (interactive) (iv-application-open "org.lispm.stickies")))))

(defun iv-app-finder (path)
  "Route only installed directories from the viewer to the shared host."
  (let* ((path (directory-file-name path))
         (id (file-name-base path))
         (base (expand-file-name "Applications/" (or (getenv "LISPM_APP_HOME") "~/.lispm/user"))))
    (when (and (member id iv-app-installed)
               (equal path (expand-file-name (concat id ".lapp") base)))
      (iv-application-open id)
      t)))
(when (equal lds-role "viewer")
  (with-eval-after-load 'lispm-finder
    (add-hook 'lispm-finder-open-directory-functions #'iv-app-finder)))

(defun iv-app-manager ()
  "Open the original Apps control panel in the shared application host."
  (interactive) (iv-application-open "org.lispm.settings-apps"))
(defun iv-system-settings () (interactive) (iv-application-open "org.lispm.settings"))
(defun iv-system-menu () (interactive) (iv-application-open "org.lispm.system-menu"))
(when (equal lds-role "viewer")
  (keymap-local-set "C-c m" #'iv-system-menu)
  (keymap-local-set "C-c e" #'iv-editor-open))
