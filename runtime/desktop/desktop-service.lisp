;;;; desktop-service.lisp --- Independent LispM Desktop core service

;; Copyright (C) 2026  Ryan.K
;; SPDX-License-Identifier: AGPL-3.0-or-later

;; This program is free software; you can redistribute it and/or modify
;; it under the terms of the GNU Affero General Public License as published
;; by the Free Software Foundation, either version 3 of the License, or
;; (at your option) any later version.

;; This program is distributed in the hope that it will be useful,
;; but WITHOUT ANY WARRANTY; without even the implied warranty of
;; MERCHANTABILITY or FITNESS FOR A PARTICULAR PURPOSE.  See the
;; GNU Affero General Public License for more details.

;;; Commentary:
;; LispM desktop state, window management and menu commands implemented
;; in Common Lisp and running as their own process on the Unified IPC
;; broker.  GNU Emacs and the original LispM Desktop still render the
;; Platinum interface; this service keeps desktop policy alive while an
;; editor is busy, stopped or restarting.  It does not replace the App
;; Kit, Launch Services or .lapp bundles: launch requests are published
;; for the compatibility runtime, which still performs them.
;;
;; Run:
;;   sbcl --non-interactive --no-sysinit --no-userinit \
;;        --load runtime/desktop/desktop-service.lisp -- --broker SOCKET

(require :sb-bsd-sockets)
(require :sb-posix)

(defpackage #:lispm-kernel/json
  (:use #:common-lisp)
  (:export #:json-error #:parse-json #:encode-json #:json-object
           #:make-json-object #:json-object-p #:json-object-pairs
           #:json-number #:json-number-p #:json-number-text #:json-get))

(defparameter *desktop-root*
  (truename (merge-pathnames "../../"
                             (make-pathname :name nil :type nil
                                            :defaults *load-truename*))))
(load (merge-pathnames "runtime/kernel/src/json.lisp" *desktop-root*))

(defpackage #:lispm-desktop
  (:use #:common-lisp)
  (:import-from #:lispm-kernel/json
                #:parse-json #:encode-json #:json-object #:make-json-object
                #:json-object-p #:json-object-pairs #:json-number-p
                #:json-number-text #:json-get #:json-error))

(in-package #:lispm-desktop)

(defconstant +service-name+ "org.lispm.desktop")
(defconstant +service-version+ 1)
(defconstant +protocol-version+ 1)
(defconstant +max-windows+ 256)
(defconstant +max-apps+ 128)

(defparameter *methods*
  '("desktop.status" "desktop.state.sync" "desktop.stats"
    "desktop.command" "session.attach" "session.detach"
    "app.register" "app.launch" "app.close" "app.list"
    "window.open" "window.close" "window.focus" "window.configure"
    "window.zoom" "window.minimize" "window.cascade" "window.tile"
    "window.list" "menu.get" "menu.invoke"))

;;; ------------------------------------------------------------------
;;; JSON helpers
;;; ------------------------------------------------------------------

(defun jo (&rest pairs)
  (make-json-object
   (loop for (key value) on pairs by #'cddr
         collect (cons key value))))

(defun ja (items)
  (if items (coerce items 'vector) :empty-array))

(defun jstr (object key &optional (default ""))
  (let ((value (json-get object key)))
    (if (stringp value) value default)))

(defun jint (object key &optional default)
  (let ((value (json-get object key)))
    (cond ((integerp value) value)
          ((json-number-p value)
           (handler-case (parse-integer (json-number-text value))
             (error () default)))
          (t default))))

(defun jbool (object key default)
  (let ((value (json-get object key)))
    (if (null value) default t)))

(defun valid-id (value &optional (max 96))
  (and (stringp value)
       (<= 1 (length value) max)
       (char<= #\a (char value 0) #\z)
       (every (lambda (c)
                (or (char<= #\a c #\z) (char<= #\0 c #\9)
                    (char= c #\.) (char= c #\-) (char= c #\_)))
              value)))

(defun valid-window-id (value)
  (and (stringp value)
       (<= 1 (length value) 96)
       (every (lambda (c)
                (or (char<= #\a c #\z) (char<= #\A c #\Z)
                    (char<= #\0 c #\9) (char= c #\.) (char= c #\-)
                    (char= c #\_)))
              value)))

;;; ------------------------------------------------------------------
;;; Errors and state
;;; ------------------------------------------------------------------

(define-condition desktop-error (error)
  ((code :initarg :code :reader desktop-error-code)
   (message :initarg :message :reader desktop-error-message)
   (retryable :initarg :retryable :initform nil :reader desktop-error-retryable)
   (detail :initarg :detail :initform nil :reader desktop-error-detail))
  (:report (lambda (c s)
             (format s "~A: ~A" (desktop-error-code c)
                     (desktop-error-message c)))))

(defun fail (code message &key retryable detail)
  (error 'desktop-error :code code :message message
         :retryable retryable :detail detail))

(defstruct dapp
  id name version kind (running t) windows args launched)

(defstruct dwindow
  id app title (x 32) (y 32) (width 480) (height 320) (z 0)
  (state "normal") (visible t) (focused nil) (order 0)
  (restore-x nil) (restore-y nil) (restore-width nil) (restore-height nil)
  (created 0))

(defstruct desktop
  (apps (make-hash-table :test #'equal))
  (windows (make-hash-table :test #'equal))
  (order 0)
  (serial 0)
  (epoch 1)
  (revision 0)
  (focused-window nil)
  (focused-app nil)
  (attached-session nil)
  (state-file nil))

;;; ------------------------------------------------------------------
;;; Serialization
;;; ------------------------------------------------------------------

(defun app-json (app)
  (jo "id" (dapp-id app) "name" (dapp-name app)
      "version" (dapp-version app) "kind" (dapp-kind app)
      "running" (if (dapp-running app) t :false)
      "windows" (ja (copy-list (dapp-windows app)))
      "args" (ja (copy-list (dapp-args app)))
      "launched" (dapp-launched app)))

(defun window-json (win)
  (jo "id" (dwindow-id win) "app" (dwindow-app win)
      "title" (dwindow-title win)
      "x" (dwindow-x win) "y" (dwindow-y win)
      "width" (dwindow-width win) "height" (dwindow-height win)
      "z" (dwindow-z win) "order" (dwindow-order win)
      "state" (dwindow-state win)
      "visible" (if (dwindow-visible win) t :false)
      "focused" (if (dwindow-focused win) t :false)))

(defun window-snapshot-json (win)
  (jo "id" (dwindow-id win) "app" (dwindow-app win)
      "title" (dwindow-title win)
      "x" (dwindow-x win) "y" (dwindow-y win)
      "width" (dwindow-width win) "height" (dwindow-height win)
      "z" (dwindow-z win) "order_key" (dwindow-order win)
      "state" (dwindow-state win)
      "visible" (if (dwindow-visible win) t :false)
      "focused" (if (dwindow-focused win) t :false)
      "restore" (jo "x" (or (dwindow-restore-x win) :null)
                    "y" (or (dwindow-restore-y win) :null)
                    "width" (or (dwindow-restore-width win) :null)
                    "height" (or (dwindow-restore-height win) :null))))

(defun sorted-windows (desktop)
  (sort (loop for w being the hash-values of (desktop-windows desktop)
              collect w)
        (lambda (a b)
          (if (= (dwindow-z a) (dwindow-z b))
              (< (dwindow-order a) (dwindow-order b))
              (< (dwindow-z a) (dwindow-z b))))))

(defun sorted-apps (desktop)
  (sort (loop for a being the hash-values of (desktop-apps desktop)
              collect a)
        (lambda (a b) (string< (dapp-id a) (dapp-id b)))))

(defun menu-item-json (id title &key (enabled t))
  (jo "id" id "title" title "enabled" (if enabled t :false)))

(defun menu-json (id title items)
  (jo "id" id "title" title "items" (ja items)))

(defun base-menu-json (desktop)
  (let ((windows
          (loop for w in (sorted-windows desktop)
                when (dwindow-visible w)
                  collect (jo "id" (dwindow-id w)
                              "title" (dwindow-title w)
                              "enabled" t
                              "checked" (if (dwindow-focused w) t :false)))))
    (jo "menus"
        (ja (list
             (menu-json "apple" "Apple"
                        (list (menu-item-json "about" "About LispM")
                              (menu-item-json "control-panels" "Control Panels")
                              (menu-item-json "restart" "Restart")))
             (menu-json "file" "File"
                        (list (menu-item-json "new-window" "New Window")
                              (menu-item-json
                               "close-window" "Close Window"
                               :enabled (not (null (desktop-focused-window desktop))))
                              (menu-item-json "print" "Print")))
             (menu-json "edit" "Edit"
                        (list (menu-item-json "cut" "Cut")
                              (menu-item-json "copy" "Copy")
                              (menu-item-json "paste" "Paste")
                              (menu-item-json "select-all" "Select All")))
             (menu-json "view" "View"
                        (list (menu-item-json "by-icon" "by Icon")
                              (menu-item-json "by-name" "by Name")))
             (menu-json "special" "Special"
                        (list (menu-item-json "empty-trash" "Empty Trash")
                              (menu-item-json "restart" "Restart")
                              (menu-item-json "shut-down" "Shut Down")))
             (menu-json "window" "Window"
                        (if windows windows
                            (list (menu-item-json "none" "No Open Windows"
                                                  :enabled nil))))
             (menu-json "help" "Help"
                        (list (menu-item-json "guide" "LispM Guide"))))))))

(defun desktop-snapshot (desktop)
  (jo "protocol" +protocol-version+
      "epoch" (desktop-epoch desktop)
      "revision" (desktop-revision desktop)
      "focused_window" (or (desktop-focused-window desktop) :null)
      "focused_app" (or (desktop-focused-app desktop) :null)
      "attached_session" (or (desktop-attached-session desktop) :null)
      "windows" (ja (mapcar #'window-snapshot-json (sorted-windows desktop)))
      "apps" (ja (mapcar #'app-json (sorted-apps desktop)))
      "menu" (base-menu-json desktop)))

(defun desktop-status-json (desktop)
  (jo "service" +service-name+ "version" +service-version+
      "epoch" (desktop-epoch desktop)
      "revision" (desktop-revision desktop)
      "windows" (hash-table-count (desktop-windows desktop))
      "apps" (hash-table-count (desktop-apps desktop))
      "focused_window" (or (desktop-focused-window desktop) :null)
      "focused_app" (or (desktop-focused-app desktop) :null)
      "attached_session" (or (desktop-attached-session desktop) :null)
      "state_file" (if (desktop-state-file desktop)
                       (namestring (desktop-state-file desktop))
                       :null)))

;;; ------------------------------------------------------------------
;;; Persistence
;;; ------------------------------------------------------------------

(defun desktop-save (desktop)
  (let ((path (desktop-state-file desktop)))
    (when path
      (ignore-errors
        (let* ((tmp (format nil "~A.tmp.~D" (namestring path)
                            (sb-posix:getpid)))
               (rows (with-output-to-string (out)
                       (write-string
                        (encode-json
                         (jo "epoch" (desktop-epoch desktop)
                             "revision" (desktop-revision desktop)
                             "order" (desktop-order desktop)
                             "serial" (desktop-serial desktop)
                             "focused_window"
                             (or (desktop-focused-window desktop) :null)
                             "focused_app"
                             (or (desktop-focused-app desktop) :null)
                             "attached_session"
                             (or (desktop-attached-session desktop) :null)
                             "windows"
                             (ja (mapcar #'window-snapshot-json
                                         (sorted-windows desktop)))
                             "apps"
                             (ja (mapcar #'app-json
                                         (sorted-apps desktop)))))
                        out)))
               (old-mask (sb-posix:umask #o077)))
          (unwind-protect
               (progn
                 (with-open-file (stream tmp :direction :output
                                         :if-exists :supersede
                                         :if-does-not-exist :create
                                         :external-format :utf-8)
                   (write-string rows stream))
                 (sb-posix:rename tmp (namestring path)))
            (sb-posix:umask old-mask)
            (when (probe-file tmp)
              (ignore-errors (delete-file tmp)))))))))

(defun load-apps (desktop obj)
  (let ((apps (json-get obj "apps")))
    (when (listp apps)
      (dolist (row apps)
        (when (json-object-p row)
          (let ((id (jstr row "id")))
            (when (valid-id id)
              (setf (gethash id (desktop-apps desktop))
                    (make-dapp
                     :id id
                     :name (jstr row "name" id)
                     :version (jstr row "version" "1.0.0")
                     :kind (jstr row "kind" "app")
                     :running (jbool row "running" t)
                     :args (let ((a (json-get row "args")))
                             (if (listp a) (remove-if-not #'stringp a) nil))
                     :launched (jint row "launched" 0))))))))))

(defun load-windows (desktop obj)
  (let ((wins (json-get obj "windows")))
    (when (listp wins)
      (dolist (row wins)
        (when (json-object-p row)
          (let* ((id (jstr row "id"))
                 (restore (json-get row "restore"))
                 (win (make-dwindow
                       :id id
                       :app (jstr row "app" "org.lispm.app")
                       :title (jstr row "title" id)
                       :x (jint row "x" 32)
                       :y (jint row "y" 32)
                       :width (jint row "width" 480)
                       :height (jint row "height" 320)
                       :z (jint row "z" 0)
                       :order (jint row "order_key" 0)
                       :state (jstr row "state" "normal")
                       :visible (jbool row "visible" t)
                       :focused (jbool row "focused" nil)
                       :restore-x (and (json-object-p restore)
                                       (jint restore "x" nil))
                       :restore-y (and (json-object-p restore)
                                       (jint restore "y" nil))
                       :restore-width (and (json-object-p restore)
                                           (jint restore "width" nil))
                       :restore-height (and (json-object-p restore)
                                            (jint restore "height" nil)))))
            (when (valid-window-id id)
              (setf (gethash id (desktop-windows desktop)) win)
              (let ((app (gethash (dwindow-app win) (desktop-apps desktop))))
                (unless app
                  (setf app (make-dapp :id (dwindow-app win)
                                       :name (dwindow-app win)
                                       :version "1.0.0" :kind "app"
                                       :running t :launched 0))
                  (setf (gethash (dapp-id app) (desktop-apps desktop)) app))
                (pushnew (dwindow-id win) (dapp-windows app)
                         :test #'string=)))))))))

(defun load-desktop-state (desktop path)
  (let* ((text (with-open-file (in path :external-format :utf-8)
                 (let ((s (make-string (file-length in))))
                   (read-sequence s in)
                   s)))
         (obj (parse-json text)))
    (setf (desktop-epoch desktop) (jint obj "epoch" 1)
          (desktop-revision desktop) (jint obj "revision" 0)
          (desktop-order desktop) (jint obj "order" 0)
          (desktop-serial desktop) (jint obj "serial" 0)
          (desktop-focused-window desktop)
          (let ((v (json-get obj "focused_window")))
            (and (stringp v) v))
          (desktop-focused-app desktop)
          (let ((v (json-get obj "focused_app")))
            (and (stringp v) v))
          (desktop-attached-session desktop)
          (let ((v (json-get obj "attached_session")))
            (and (stringp v) v)))
    (load-apps desktop obj)
    (load-windows desktop obj)))

(defun load-desktop (path)
  (let ((desktop (make-desktop :state-file (when path (pathname path)))))
    (when (and path (probe-file path))
      (handler-case
          (load-desktop-state desktop path)
        (error (e)
          (format *error-output* "desktop state load failed: ~A~%" e))))
    desktop))

;;; ------------------------------------------------------------------
;;; Window management
;;; ------------------------------------------------------------------

(defun touch (desktop)
  (incf (desktop-revision desktop))
  (desktop-save desktop))

(defun ensure-app (desktop id &key name version kind)
  (let ((app (gethash id (desktop-apps desktop))))
    (unless app
      (when (>= (hash-table-count (desktop-apps desktop)) +max-apps+)
        (fail "saturated" "Application limit reached" :retryable t))
      (setf app (make-dapp :id id :name (or name id)
                           :version (or version "1.0.0")
                           :kind (or kind "app")
                           :running t :launched (get-universal-time)))
      (setf (gethash id (desktop-apps desktop)) app))
    app))

(defun next-window-id (desktop)
  (loop
    (incf (desktop-serial desktop))
    (let ((id (format nil "win-~D" (desktop-serial desktop))))
      (unless (gethash id (desktop-windows desktop))
        (return id)))))

(defun raise-window (desktop win)
  (incf (desktop-order desktop))
  (setf (dwindow-z win) (desktop-order desktop)
        (dwindow-order win) (desktop-order desktop)))

(defun set-focus (desktop win)
  (let ((old (and (desktop-focused-window desktop)
                  (gethash (desktop-focused-window desktop)
                           (desktop-windows desktop)))))
    (when old (setf (dwindow-focused old) nil)))
  (if win
      (progn
        (raise-window desktop win)
        (setf (dwindow-focused win) t
              (dwindow-visible win) t
              (dwindow-state win) (if (string= (dwindow-state win) "minimized")
                                      "normal"
                                      (dwindow-state win))
              (desktop-focused-window desktop) (dwindow-id win)
              (desktop-focused-app desktop) (dwindow-app win)))
      (setf (desktop-focused-window desktop) nil
            (desktop-focused-app desktop) nil)))

(defun top-visible-window (desktop &optional except)
  (find-if (lambda (w)
             (and (dwindow-visible w)
                  (not (string= (dwindow-state w) "minimized"))
                  (not (and except (string= (dwindow-id w) except)))))
           (reverse (sorted-windows desktop))))

(defun cascade-position (desktop)
  (let ((n (mod (hash-table-count (desktop-windows desktop)) 8)))
    (values (+ 32 (* n 24)) (+ 32 (* n 24)))))

(defun create-window (desktop app title &key id x y width height z)
  (when (>= (hash-table-count (desktop-windows desktop)) +max-windows+)
    (fail "saturated" "Window limit reached" :retryable t))
  (multiple-value-bind (cx cy) (cascade-position desktop)
    (let* ((wid (or id (next-window-id desktop)))
           (win (make-dwindow
                 :id wid :app (dapp-id app)
                 :title (if (and (stringp title) (plusp (length title)))
                            title (dapp-name app))
                 :x (or x cx) :y (or y cy)
                 :width (or width 480) :height (or height 320)
                 :z (or z (incf (desktop-order desktop)))
                 :order (desktop-order desktop)
                 :created (get-universal-time))))
      (when (gethash wid (desktop-windows desktop))
        (fail "conflict" "Window id is in use" :detail (jo "id" wid)))
      (setf (gethash wid (desktop-windows desktop)) win)
      (pushnew wid (dapp-windows app) :test #'string=)
      (setf (dapp-running app) t)
      win)))

(defun close-window-internal (desktop win)
  (setf (dwindow-state win) "closed"
        (dwindow-visible win) nil
        (dwindow-focused win) nil)
  (let ((app (gethash (dwindow-app win) (desktop-apps desktop))))
    (when app
      (setf (dapp-windows app)
            (remove (dwindow-id win) (dapp-windows app) :test #'string=))
      (unless (dapp-windows app)
        (setf (dapp-running app) nil))))
  (when (equal (desktop-focused-window desktop) (dwindow-id win))
    (set-focus desktop (top-visible-window desktop (dwindow-id win))))
  (remhash (dwindow-id win) (desktop-windows desktop)))

(defun window-public (win)
  (when win
    (jo "id" (dwindow-id win) "app" (dwindow-app win)
        "title" (dwindow-title win)
        "x" (dwindow-x win) "y" (dwindow-y win)
        "width" (dwindow-width win) "height" (dwindow-height win)
        "z" (dwindow-z win) "state" (dwindow-state win)
        "visible" (if (dwindow-visible win) t :false))))

(defun require-window (desktop params)
  (let* ((id (jstr params "id"))
         (win (gethash id (desktop-windows desktop))))
    (unless win (fail "not-found" (format nil "Unknown window ~A" id)))
    win))

(defun require-app (desktop params)
  (let* ((id (jstr params "id"))
         (app (gethash id (desktop-apps desktop))))
    (unless app (fail "not-found" (format nil "Unknown application ~A" id)))
    app))

;;; ------------------------------------------------------------------
;;; Methods
;;; ------------------------------------------------------------------

(defun method-app-register (desktop params)
  (let* ((id (jstr params "id"))
         (name (jstr params "name" id))
         (version (jstr params "version" "1.0.0"))
         (kind (jstr params "kind" "app")))
    (unless (valid-id id)
      (fail "invalid-request" "Invalid application id"))
    (let ((app (ensure-app desktop id :name name :version version :kind kind)))
      (setf (dapp-name app) name
            (dapp-version app) version
            (dapp-kind app) kind)
      (touch desktop)
      (jo "app" (app-json app) "revision" (desktop-revision desktop)))))

(defun method-app-launch (desktop params)
  (let* ((id (jstr params "id"))
         (name (jstr params "name" id))
         (version (jstr params "version" "1.0.0"))
         (kind (jstr params "kind" "app"))
         (args (let ((a (json-get params "args")))
                 (if (listp a) (remove-if-not #'stringp a) nil)))
         (single (jbool params "single_instance" t)))
    (unless (valid-id id)
      (fail "invalid-request" "Invalid application id"))
    (let* ((app (ensure-app desktop id :name name :version version :kind kind))
           (existing (and single
                          (gethash (car (last (dapp-windows app)))
                                   (desktop-windows desktop))))
           (win existing))
      (unless existing
        (setf win (create-window desktop app name))
        (setf (dapp-launched app) (get-universal-time)
              (dapp-args app) args))
      (set-focus desktop win)
      (touch desktop)
      (jo "app" (app-json app)
          "window" (window-public win)
          "focused" (desktop-focused-window desktop)
          "launch_requested" t
          "existing" (if existing t :false)
          "epoch" (desktop-epoch desktop)
          "revision" (desktop-revision desktop)))))

(defun method-app-close (desktop params)
  (let* ((app (require-app desktop params))
         (windows (copy-list (dapp-windows app))))
    (dolist (wid windows)
      (let ((win (gethash wid (desktop-windows desktop))))
        (when win (close-window-internal desktop win))))
    (setf (dapp-running app) nil
          (dapp-windows app) nil)
    (touch desktop)
    (jo "app" (dapp-id app) "closed" t
        "revision" (desktop-revision desktop)
        "focused" (or (desktop-focused-window desktop) :null))))

(defun method-app-list (desktop params)
  (declare (ignore params))
  (jo "apps" (ja (mapcar #'app-json (sorted-apps desktop)))
      "revision" (desktop-revision desktop)))

(defun method-window-open (desktop params)
  (let* ((app-id (jstr params "app" "org.lispm.finder"))
         (app (cond ((gethash app-id (desktop-apps desktop)))
                    ((valid-id app-id)
                     (ensure-app desktop app-id
                                 :name (jstr params "title" app-id)))
                    (t (fail "invalid-request" "Invalid application id"))))
         (wid (let ((raw (json-get params "id")))
                (cond ((null raw) nil)
                      ((stringp raw) raw)
                      (t (fail "invalid-request" "Invalid window id")))))
         (title (jstr params "title" (dapp-name app)))
         (x (jint params "x" nil))
         (y (jint params "y" nil))
         (width (jint params "width" 480))
         (height (jint params "height" 320)))
    (when wid
      (unless (valid-window-id wid)
        (fail "invalid-request" "Invalid window id")))
    (when (or (< width 1) (> width 8192) (< height 1) (> height 8192))
      (fail "invalid-request" "Invalid window size"))
    (let ((win (create-window desktop app title :id wid :x x :y y
                              :width width :height height)))
      (set-focus desktop win)
      (touch desktop)
      (jo "window" (window-public win)
          "focused" (desktop-focused-window desktop)
          "epoch" (desktop-epoch desktop)
          "revision" (desktop-revision desktop)))))

(defun method-window-close (desktop params)
  (let* ((win (require-window desktop params))
         (wid (dwindow-id win)))
    (close-window-internal desktop win)
    (touch desktop)
    (jo "closed" wid
        "focused" (or (desktop-focused-window desktop) :null)
        "revision" (desktop-revision desktop))))

(defun method-window-focus (desktop params)
  (let ((win (require-window desktop params)))
    (set-focus desktop win)
    (touch desktop)
    (jo "focused" (desktop-focused-window desktop)
        "app" (desktop-focused-app desktop)
        "window" (window-public win)
        "epoch" (desktop-epoch desktop)
        "revision" (desktop-revision desktop))))

(defun method-window-configure (desktop params)
  (let* ((win (require-window desktop params))
         (x (jint params "x" (dwindow-x win)))
         (y (jint params "y" (dwindow-y win)))
         (width (jint params "width" (dwindow-width win)))
         (height (jint params "height" (dwindow-height win)))
         (title (if (json-get params "title")
                    (jstr params "title" (dwindow-title win))
                    (dwindow-title win)))
         (state (if (json-get params "state")
                    (jstr params "state" (dwindow-state win))
                    (dwindow-state win))))
    (when (or (< x -100000) (> x 100000) (< y -100000) (> y 100000))
      (fail "invalid-request" "Invalid window position"))
    (when (or (< width 1) (> width 8192) (< height 1) (> height 8192))
      (fail "invalid-request" "Invalid window size"))
    (unless (member state '("normal" "zoomed" "minimized") :test #'string=)
      (fail "invalid-request" "Invalid window state"))
    (setf (dwindow-x win) x
          (dwindow-y win) y
          (dwindow-width win) width
          (dwindow-height win) height
          (dwindow-title win) title
          (dwindow-state win) state)
    (when (json-get params "visible")
      (setf (dwindow-visible win) (jbool params "visible" t)))
    (when (string= state "minimized")
      (setf (dwindow-visible win) nil)
      (when (equal (desktop-focused-window desktop) (dwindow-id win))
        (set-focus desktop (top-visible-window desktop (dwindow-id win)))))
    (touch desktop)
    (jo "window" (window-public win)
        "focused" (or (desktop-focused-window desktop) :null)
        "revision" (desktop-revision desktop))))

(defun method-window-zoom (desktop params)
  (let ((win (require-window desktop params)))
    (if (string= (dwindow-state win) "zoomed")
        (setf (dwindow-state win) "normal"
              (dwindow-x win) (or (dwindow-restore-x win) (dwindow-x win))
              (dwindow-y win) (or (dwindow-restore-y win) (dwindow-y win))
              (dwindow-width win) (or (dwindow-restore-width win)
                                      (dwindow-width win))
              (dwindow-height win) (or (dwindow-restore-height win)
                                       (dwindow-height win)))
        (setf (dwindow-restore-x win) (dwindow-x win)
              (dwindow-restore-y win) (dwindow-y win)
              (dwindow-restore-width win) (dwindow-width win)
              (dwindow-restore-height win) (dwindow-height win)
              (dwindow-state win) "zoomed"
              (dwindow-x win) 0
              (dwindow-y win) 0
              (dwindow-width win) (jint params "width" 1024)
              (dwindow-height win) (jint params "height" 768)))
    (touch desktop)
    (jo "window" (window-public win)
        "revision" (desktop-revision desktop))))

(defun method-window-minimize (desktop params)
  (let* ((win (require-window desktop params))
         (minimize (jbool params "minimize" t)))
    (if minimize
        (progn
          (setf (dwindow-state win) "minimized"
                (dwindow-visible win) nil)
          (when (equal (desktop-focused-window desktop) (dwindow-id win))
            (set-focus desktop (top-visible-window desktop (dwindow-id win)))))
        (progn
          (setf (dwindow-state win) "normal"
                (dwindow-visible win) t)
          (set-focus desktop win)))
    (touch desktop)
    (jo "window" (window-public win)
        "focused" (or (desktop-focused-window desktop) :null)
        "revision" (desktop-revision desktop))))

(defun method-window-cascade (desktop params)
  (declare (ignore params))
  (let ((n 0))
    (dolist (win (sorted-windows desktop))
      (when (and (dwindow-visible win)
                 (not (string= (dwindow-state win) "minimized")))
        (setf (dwindow-x win) (+ 32 (* (mod n 8) 24))
              (dwindow-y win) (+ 32 (* (mod n 8) 24)))
        (incf n)))
    (touch desktop)
    (jo "arranged" n "revision" (desktop-revision desktop))))

(defun method-window-tile (desktop params)
  (let* ((width (jint params "width" 1024))
         (height (jint params "height" 768))
         (rows (remove-if-not
                (lambda (w)
                  (and (dwindow-visible w)
                       (not (string= (dwindow-state w) "minimized"))))
                (sorted-windows desktop)))
         (n (length rows))
         (cols (cond ((= n 0) 1)
                     ((<= n 2) n)
                     ((<= n 4) 2)
                     (t 3)))
         (nrows (ceiling n cols))
         (cell-w (floor width cols))
         (cell-h (floor height (max 1 nrows)))
         (i 0))
    (dolist (win rows)
      (let ((col (mod i cols))
            (row (floor i cols)))
        (setf (dwindow-x win) (* col cell-w)
              (dwindow-y win) (* row cell-h)
              (dwindow-width win) cell-w
              (dwindow-height win) cell-h))
      (incf i))
    (touch desktop)
    (jo "arranged" n "cols" cols "revision" (desktop-revision desktop))))

(defun method-window-list (desktop params)
  (declare (ignore params))
  (jo "windows" (ja (mapcar #'window-json (sorted-windows desktop)))
      "focused" (or (desktop-focused-window desktop) :null)
      "epoch" (desktop-epoch desktop)
      "revision" (desktop-revision desktop)))

(defun method-menu-get (desktop params)
  (declare (ignore params))
  (jo "menu" (base-menu-json desktop)
      "revision" (desktop-revision desktop)))

(defun find-menu-item (desktop menu-id item-id)
  (let* ((menu-json (base-menu-json desktop))
         (menus (json-get menu-json "menus"))
         (menu (find-if (lambda (m) (string= (jstr m "id") menu-id)) menus))
         (items (and menu (json-get menu "items")))
         (item (and items
                    (find-if (lambda (i) (string= (jstr i "id") item-id))
                             items))))
    (unless item (fail "not-found" "Unknown menu item"))
    item))

(defun method-menu-invoke (desktop params)
  (let* ((menu-id (jstr params "menu"))
         (item-id (jstr params "item"))
         (item (find-menu-item desktop menu-id item-id)))
    (unless (jbool item "enabled" t)
      (fail "conflict" "Menu item is disabled"
            :detail (jo "menu" menu-id "item" item-id)))
    (cond
      ((and (string= menu-id "file") (string= item-id "new-window"))
       (ensure-app desktop "org.lispm.finder" :name "Finder")
       (let ((result (method-window-open
                      desktop (jo "app" "org.lispm.finder"
                                  "title" "Finder"))))
         (jo "menu" menu-id "item" item-id "action" "new-window"
             "result" result "revision" (desktop-revision desktop))))
      ((and (string= menu-id "file") (string= item-id "close-window"))
       (if (desktop-focused-window desktop)
           (let ((result (method-window-close
                          desktop (jo "id" (desktop-focused-window desktop)))))
             (jo "menu" menu-id "item" item-id "action" "close-window"
                 "result" result "revision" (desktop-revision desktop)))
           (jo "menu" menu-id "item" item-id "action" "close-window"
               "result" (jo "closed" :null)
               "revision" (desktop-revision desktop))))
      ((string= menu-id "window")
       (let ((win (gethash item-id (desktop-windows desktop))))
         (when win
           (set-focus desktop win)
           (touch desktop))
         (jo "menu" menu-id "item" item-id "action" "focus-window"
             "focused" (or (desktop-focused-window desktop) :null)
             "revision" (desktop-revision desktop))))
      (t
       (jo "menu" menu-id "item" item-id "action" "dispatch"
           "command" (jo "menu" menu-id "item" item-id)
           "revision" (desktop-revision desktop))))))

(defun method-desktop-command (desktop params)
  (let ((name (jstr params "name")))
    (cond
      ((string= name "cascade")
       (method-window-cascade desktop params))
      ((string= name "tile")
       (method-window-tile desktop params))
      ((string= name "cycle-focus")
       (let* ((rows (remove-if-not #'dwindow-visible (sorted-windows desktop)))
              (current (desktop-focused-window desktop))
              (ids (mapcar #'dwindow-id rows))
              (next (or (cadr (member current ids :test #'string=))
                        (car ids))))
         (if next
             (progn
               (set-focus desktop (gethash next (desktop-windows desktop)))
               (touch desktop)
               (jo "action" name
                   "focused" (desktop-focused-window desktop)
                   "revision" (desktop-revision desktop)))
             (jo "action" name "focused" :null
                 "revision" (desktop-revision desktop)))))
      ((string= name "zoom-front")
       (if (desktop-focused-window desktop)
           (method-window-zoom desktop
                               (jo "id" (desktop-focused-window desktop)))
           (fail "not-found" "No focused window")))
      ((string= name "close-front")
       (if (desktop-focused-window desktop)
           (method-window-close desktop
                                (jo "id" (desktop-focused-window desktop)))
           (fail "not-found" "No focused window")))
      ((string= name "minimize-all")
       (let ((n 0))
         (dolist (win (sorted-windows desktop))
           (when (dwindow-visible win)
             (setf (dwindow-state win) "minimized"
                   (dwindow-visible win) nil)
             (incf n)))
         (set-focus desktop nil)
         (touch desktop)
         (jo "action" name "arranged" n
             "revision" (desktop-revision desktop))))
      (t
       (fail "not-found"
             (format nil "Unknown desktop command ~A" name))))))

(defun method-session-attach (desktop params)
  (let ((session (jstr params "session" "org.lispm.emacs")))
    (unless (valid-id session)
      (fail "invalid-request" "Invalid session id"))
    (incf (desktop-epoch desktop))
    (setf (desktop-attached-session desktop) session)
    (incf (desktop-revision desktop))
    (desktop-save desktop)
    (jo "session" session
        "epoch" (desktop-epoch desktop)
        "revision" (desktop-revision desktop)
        "snapshot" (desktop-snapshot desktop))))

(defun method-session-detach (desktop params)
  (declare (ignore params))
  (setf (desktop-attached-session desktop) nil)
  (touch desktop)
  (jo "detached" t
      "epoch" (desktop-epoch desktop)
      "revision" (desktop-revision desktop)))

(defun method-desktop-state-sync (desktop params)
  (declare (ignore params))
  (desktop-snapshot desktop))

(defun method-desktop-stats (desktop params)
  (declare (ignore params))
  (jo "service" +service-name+ "version" +service-version+
      "windows" (hash-table-count (desktop-windows desktop))
      "apps" (hash-table-count (desktop-apps desktop))
      "epoch" (desktop-epoch desktop)
      "revision" (desktop-revision desktop)
      "order" (desktop-order desktop)
      "state_file" (if (desktop-state-file desktop)
                       (namestring (desktop-state-file desktop))
                       :null)))

(defun session-fence (desktop params)
  (let* ((raw (json-get params "epoch"))
         (epoch (cond ((integerp raw) raw)
                      ((json-number-p raw)
                       (handler-case (parse-integer (json-number-text raw))
                         (error () nil)))
                      (t nil))))
    (when (and epoch (/= epoch (desktop-epoch desktop)))
      (fail "stale" "Desktop epoch is stale"
            :retryable t
            :detail (jo "epoch" (desktop-epoch desktop)
                        "snapshot_required" t)))))

(defun dispatch-desktop (desktop method params)
  (cond
    ((string= method "desktop.status")
     (values (desktop-status-json desktop) nil nil))
    ((string= method "desktop.stats")
     (values (method-desktop-stats desktop params) nil nil))
    ((string= method "desktop.state.sync")
     (values (method-desktop-state-sync desktop params) nil nil))
    ((string= method "session.attach")
     (let ((result (method-session-attach desktop params)))
       (values result "desktop.state"
               (jo "state" "attached"
                   "session" (jstr result "session")
                   "epoch" (desktop-epoch desktop)
                   "revision" (desktop-revision desktop)))))
    ((string= method "session.detach")
     (let ((result (method-session-detach desktop params)))
       (values result "desktop.state"
               (jo "state" "detached"
                   "epoch" (desktop-epoch desktop)
                   "revision" (desktop-revision desktop)))))
    ((string= method "app.register")
     (let ((result (method-app-register desktop params)))
       (values result "desktop.app"
               (jo "event" "registered"
                   "app" (jstr (json-get result "app") "id")
                   "revision" (desktop-revision desktop)))))
    ((string= method "app.launch")
     (session-fence desktop params)
     (let ((result (method-app-launch desktop params)))
       (values result "desktop.launch"
               (jo "event" "launch-requested"
                   "app" (jstr (json-get result "app") "id")
                   "window" (json-get (json-get result "window") "id")
                   "revision" (desktop-revision desktop)))))
    ((string= method "app.close")
     (session-fence desktop params)
     (let ((result (method-app-close desktop params)))
       (values result "desktop.app"
               (jo "event" "closed"
                   "app" (jstr result "app")
                   "revision" (desktop-revision desktop)))))
    ((string= method "app.list")
     (values (method-app-list desktop params) nil nil))
    ((string= method "window.open")
     (session-fence desktop params)
     (let ((result (method-window-open desktop params)))
       (values result "desktop.window"
               (jo "event" "opened"
                   "window" (json-get result "window")
                   "revision" (desktop-revision desktop)))))
    ((string= method "window.close")
     (session-fence desktop params)
     (let ((result (method-window-close desktop params)))
       (values result "desktop.window"
               (jo "event" "closed"
                   "window" (jstr result "closed")
                   "revision" (desktop-revision desktop)))))
    ((string= method "window.focus")
     (session-fence desktop params)
     (let ((result (method-window-focus desktop params)))
       (values result "desktop.focus"
               (jo "event" "focused"
                   "window" (desktop-focused-window desktop)
                   "app" (desktop-focused-app desktop)
                   "revision" (desktop-revision desktop)))))
    ((string= method "window.configure")
     (session-fence desktop params)
     (let ((result (method-window-configure desktop params)))
       (values result "desktop.window"
               (jo "event" "configured"
                   "window" (json-get result "window")
                   "revision" (desktop-revision desktop)))))
    ((string= method "window.zoom")
     (session-fence desktop params)
     (let ((result (method-window-zoom desktop params)))
       (values result "desktop.window"
               (jo "event" "zoomed"
                   "window" (json-get result "window")
                   "revision" (desktop-revision desktop)))))
    ((string= method "window.minimize")
     (session-fence desktop params)
     (let ((result (method-window-minimize desktop params)))
       (values result "desktop.window"
               (jo "event" "minimized"
                   "window" (json-get result "window")
                   "revision" (desktop-revision desktop)))))
    ((string= method "window.cascade")
     (let ((result (method-window-cascade desktop params)))
       (values result "desktop.window"
               (jo "event" "arranged"
                   "revision" (desktop-revision desktop)))))
    ((string= method "window.tile")
     (let ((result (method-window-tile desktop params)))
       (values result "desktop.window"
               (jo "event" "arranged"
                   "revision" (desktop-revision desktop)))))
    ((string= method "window.list")
     (values (method-window-list desktop params) nil nil))
    ((string= method "menu.get")
     (values (method-menu-get desktop params) nil nil))
    ((string= method "menu.invoke")
     (let ((result (method-menu-invoke desktop params)))
       (values result "desktop.command"
               (jo "event" "menu-invoked"
                   "menu" (jstr params "menu")
                   "item" (jstr params "item")
                   "action" (jstr result "action")
                   "revision" (desktop-revision desktop)))))
    ((string= method "desktop.command")
     (let ((result (method-desktop-command desktop params)))
       (values result "desktop.command"
               (jo "event" "command"
                   "command" (jstr params "name")
                   "result" result
                   "revision" (desktop-revision desktop)))))
    (t
     (fail "unknown-method"
           (format nil "Desktop has no method ~A" method)))))

;;; ------------------------------------------------------------------
;;; Unified IPC transport
;;; ------------------------------------------------------------------

(defun connect-unix (path)
  (when (and (> (length path) 3) (string= path "fd:" :end1 3))
    (let ((fd (parse-integer path :start 3)))
      (unless (>= fd 3) (error "Invalid inherited IPC descriptor"))
      (return-from connect-unix
        (values (sb-sys:make-fd-stream fd :input t :external-format :utf-8)
                (sb-sys:make-fd-stream (sb-posix:dup fd) :output t :external-format :utf-8)
                nil))))
  (let ((sock (make-instance 'sb-bsd-sockets:local-socket :type :stream)))
    (sb-bsd-sockets:socket-connect sock path)
    (let* ((fd (sb-bsd-sockets:socket-file-descriptor sock))
           (out-fd (sb-posix:dup fd))
           (in (sb-bsd-sockets:socket-make-stream
                sock :input t :output nil :buffering :full
                :element-type 'character
                :external-format '(:utf-8 :replacement #\?)))
           (out (sb-sys:make-fd-stream
                 out-fd :input nil :output t :buffering :full
                 :element-type 'character
                 :external-format '(:utf-8 :replacement #\?))))
      (values in out sock))))

(defun send-json (out obj)
  (write-string (encode-json obj) out)
  (write-char #\Newline out)
  (finish-output out))

(defun read-json (in)
  (let ((line (read-line in nil nil)))
    (when line
      (handler-case
          (let ((obj (parse-json line)))
            (if (json-object-p obj) obj nil))
        (json-error () nil)))))

(defun await-response (in expected-id)
  (loop
    (let ((msg (read-json in)))
      (unless msg
        (error "IPC broker closed before response ~D" expected-id))
      (let ((id (jint msg "id" nil)))
        (when (eql id expected-id)
          (unless (jbool msg "ok" nil)
            (let ((err (json-get msg "error")))
              (error "IPC request ~D failed: ~A" expected-id
                     (if (json-object-p err)
                         (jstr err "message" "error")
                         "error"))))
          (return (json-get msg "result")))))))

(defstruct ipc-session in out socket desktop (next-id 10))

(defun ipc-publish (session topic data)
  (ignore-errors
    (incf (ipc-session-next-id session))
    (send-json (ipc-session-out session)
               (jo "v" +protocol-version+
                   "id" (ipc-session-next-id session)
                   "op" "publish"
                   "params" (jo "topic" topic "data" data)))))

(defun ipc-reply (session fid payload)
  (send-json (ipc-session-out session)
             (jo "v" +protocol-version+ "id" fid "op" "reply"
                 "ok" t "result" payload)))

(defun ipc-reply-error (session fid condition)
  (send-json (ipc-session-out session)
             (jo "v" +protocol-version+ "id" fid "op" "reply"
                 "ok" :false
                 "error" (jo "code" (desktop-error-code condition)
                             "message" (desktop-error-message condition)
                             "retryable"
                             (if (desktop-error-retryable condition) t :false)
                             "detail" (or (desktop-error-detail condition)
                                          :null)))))

(defun handle-request (session msg)
  (let* ((data (let ((d (json-get msg "data")))
                 (if (json-object-p d) d (jo))))
         (fid (jint data "id" nil))
         (method (jstr data "method"))
         (params (let ((p (json-get data "params")))
                   (if (json-object-p p) p (jo))))
         (desktop (ipc-session-desktop session)))
    (when fid
      (handler-case
          (multiple-value-bind (result topic event-data)
              (dispatch-desktop desktop method params)
            (ipc-reply session fid (or result (jo)))
            (when topic
              (ipc-publish session topic event-data)))
        (desktop-error (e)
          (ipc-reply-error session fid e))
        (error (e)
          (ipc-reply-error
           session fid
           (make-condition 'desktop-error
                           :code "internal"
                           :message (format nil "Desktop service error: ~A"
                                            e))))))))

(defun service-loop (session)
  (loop
    (let ((msg (read-json (ipc-session-in session))))
      (unless msg (return nil))
      (let ((event (jstr msg "event" "")))
        (cond
          ((string= event "request") (handle-request session msg))
          ((string= event "cancel") nil)
          (t nil))))))

(defun run-service ()
  (let* ((broker (or (sb-posix:getenv "LISPM_IPC_BROKER") ""))
         (state-file (sb-posix:getenv "LISPM_DESKTOP_STATE"))
         (args (cdr (member "--" sb-ext:*posix-argv* :test #'string=))))
    (loop while args
          for arg = (pop args)
          do (cond
               ((string= arg "--broker")
                (setf broker (or (pop args) "")))
               ((string= arg "--state-file")
                (setf state-file (pop args)))
               ((and (> (length arg) 9)
                     (string= arg "--broker=" :end2 9))
                (setf broker (subseq arg 9)))
               ((and (> (length arg) 13)
                     (string= arg "--state-file=" :end2 13))
                (setf state-file (subseq arg 13)))))
    (when (or (null broker) (string= broker ""))
      (format *error-output* "desktop service: --broker SOCKET is required~%")
      (sb-ext:exit :code 2))
    (let ((desktop (load-desktop state-file)))
      (handler-case
          (multiple-value-bind (in out sock) (connect-unix broker)
            (let ((session (make-ipc-session :in in :out out :socket sock
                                             :desktop desktop)))
              (unwind-protect
                   (progn
                     (send-json
                      out
                      (jo "v" +protocol-version+ "id" 1 "op" "hello"
                          "params" (jo "client" +service-name+
                                       "protocol"
                                       (ja (list +protocol-version+))
                                       "role" "service"
                                       "metadata"
                                       (jo "kind" "desktop-core"
                                           "language" "Common Lisp"))))
                     (await-response in 1)
                     (send-json
                      out
                      (jo "v" +protocol-version+ "id" 2 "op" "register"
                          "params" (jo "name" +service-name+
                                       "version" +service-version+
                                       "methods" (ja *methods*)
                                       "metadata"
                                       (jo "kind" "desktop-core"
                                           "source" "Common Lisp"))))
                     (await-response in 2)
                     (format *error-output* "~A registered on ~A~%"
                             +service-name+ broker)
                     (finish-output *error-output*)
                     (service-loop session))
                (if sock (ignore-errors (sb-bsd-sockets:socket-close sock))
                    (progn (ignore-errors (close in)) (ignore-errors (close out)))))))
        (error (e)
          (format *error-output* "desktop service stopped: ~A~%" e)
          (finish-output *error-output*)
          (sb-ext:exit :code 1))))))

(run-service)
