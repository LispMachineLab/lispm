;;; lispm-kernel-rmr.el --- Managed protocol-1 services -*- lexical-binding: t; -*-
;; SPDX-License-Identifier: AGPL-3.0-or-later

;;; Commentary:
;; Each registration owns one ordinary kernel.  No processes or timers
;; before first use.  See docs/RMR-API.md for policy and limits.

;;; Code:
(require 'lispm-kernel)
(require 'json)

(define-error 'lispm-rmr-error "Managed service error" 'lispm-kernel-error)
(defconst lispm-rmr-version 1)
(defvar lispm-rmr--registry (make-hash-table :test #'eq))
(defvar lispm-rmr--serial 0)

(cl-defstruct (lispm-rmr--service (:conc-name lispm-rmr-s-))
  name command capacity limit owner-limit io-limit budget retries delay log
  runtime (state 'idle) (failures 0) (restarts 0) (accepted 0) (finished 0)
  active history events last-error alarm pump ready-at draining)

(defun lispm-rmr--check (ok reason)
  (unless ok (signal 'lispm-rmr-error (list reason))))

(defun lispm-rmr--get (name)
  (or (gethash name lispm-rmr--registry)
      (signal 'lispm-rmr-error (list 'unknown-service name))))

(defun lispm-rmr--event (s kind &optional id)
  ;; Persist identifiers and outcomes only.  No payloads or error strings.
  (let ((row (list :time (float-time) :event kind :id (or id 0))))
    (push row (lispm-rmr-s-events s))
    (when-let* ((tail (nthcdr 63 (lispm-rmr-s-events s)))) (setcdr tail nil))
    (when-let* ((path (lispm-rmr-s-log s)))
      (condition-case err
          (let ((coding-system-for-write 'utf-8-unix))
            (when (and (file-exists-p path)
                       (> (file-attribute-size (file-attributes path)) 1048576))
              (rename-file path (concat path ".1") t))
            (with-file-modes #o600
              (write-region (concat (json-encode row) "\n") nil path t 'silent)))
        (error (setf (lispm-rmr-s-last-error s) err))))))

(cl-defun lispm-rmr-register (name program &key (version 1) (capacity 64)
                                   (limit 8) (owner-limit limit) (io-limit limit)
                                   (budget 64) (retries 3) (delay 0.25) log)
  "Register NAME and PROGRAM without starting it.  See docs/RMR-API.md."
  (let ((old (gethash name lispm-rmr--registry)))
    (lispm-rmr--check (or old (< (hash-table-count lispm-rmr--registry) 32)) 'service-capacity)
    (lispm-rmr--check
     (and name (symbolp name) (eql version lispm-rmr-version)
          (or (stringp program) (and (consp program) (cl-every #'stringp program)))
          (cl-every (lambda (n) (and (integerp n) (> n 0)))
                    (list capacity limit io-limit owner-limit budget))
          (<= capacity 256) (<= limit 64)
          (natnump retries) (<= retries 12) (numberp delay) (> delay 0)
          (or (null log) (and (file-name-absolute-p log) (not (file-remote-p log))
                              (not (file-symlink-p log)))))
     'invalid-configuration)
    (lispm-rmr--check (or (not old) (eq 'stopped (lispm-rmr-s-state old))) 'busy)
    (puthash name (make-lispm-rmr--service
                   :name name :command program :capacity capacity :limit limit
                   :owner-limit owner-limit :io-limit io-limit :budget budget
                   :retries retries :delay delay :log log)
             lispm-rmr--registry)
    name))

(defun lispm-rmr--find (rows id)
  (cl-find id rows :key (lambda (row) (plist-get row :id))))

(defun lispm-rmr--public (task)
  ;; The private tail begins with :input.
  (let (out)
    (while (and task (not (eq (car task) :input)))
      (push (pop task) out) (push (pop task) out))
    (nreverse out)))

(defun lispm-rmr-status (name)
  "Return a snapshot for NAME with bounded history and service events."
  (let* ((s (lispm-rmr--get name)) (rt (lispm-rmr-s-runtime s)))
    (copy-tree
     (list :version 1 :name name :state (lispm-rmr-s-state s) :draining (lispm-rmr-s-draining s)
           :restarts (lispm-rmr-s-restarts s) :failures (lispm-rmr-s-failures s)
           :last-error (lispm-rmr-s-last-error s) :accepted (lispm-rmr-s-accepted s)
           :finished (lispm-rmr-s-finished s)
           :workers (and rt (plist-get (lispm-kernel-runtime-hello rt) :workers))
           :active (mapcar #'lispm-rmr--public (lispm-rmr-s-active s))
           :history (lispm-rmr-s-history s) :events (lispm-rmr-s-events s)))))

(defun lispm-rmr--wake (s)
  (unless (or (lispm-rmr-s-pump s) (memq (lispm-rmr-s-state s) '(open stopped)))
    (setf (lispm-rmr-s-pump s) (run-at-time 0 nil #'lispm-rmr--pump s))))

(defun lispm-rmr--notify (s task state value)
  (when-let* ((cb (plist-get task :callback)))
    (condition-case err (funcall cb state value)
      (error (setf (lispm-rmr-s-last-error s) err)
             (lispm-rmr--event s 'callback-error (plist-get task :id))))))

(defun lispm-rmr--finish (s task state value)
  "Settle TASK exactly once, before invoking its callback."
  (when (memq task (lispm-rmr-s-active s))
    (when-let* ((timer (plist-get task :timer))) (cancel-timer timer))
    (setf (lispm-rmr-s-active s) (delq task (lispm-rmr-s-active s))
          (plist-get task :state) state)
    (cl-incf (lispm-rmr-s-finished s))
    (let ((id (plist-get task :id)) (now (float-time)) (start (plist-get task :submitted)))
      (push (append (lispm-rmr--public task)
                    (list :ended now :elapsed-ms (* 1000 (- now start))
                          :queue-ms (* 1000 (- (or (plist-get task :started) now) start))))
            (lispm-rmr-s-history s))
      (when-let* ((tail (nthcdr 63 (lispm-rmr-s-history s)))) (setcdr tail nil))
      (lispm-rmr--event s state id)
      (dolist (other (lispm-rmr-s-active s))
        (when (memq id (plist-get other :waiting))
          (if (eq state 'success)
              (setf (plist-get other :waiting) (delq id (plist-get other :waiting)))
            (setf (plist-get other :state) 'blocked-failed)))))
    (lispm-rmr--wake s)
    (lispm-rmr--notify s task state value)))

(defun lispm-rmr--fits-p (datum)
  "Bound structural complexity and string bytes without printing DATUM."
  (let ((left 1048576))
    (cl-labels ((walk (x)
                  (cl-decf left 16)
                  (cond ((stringp x) (cl-decf left (string-bytes x)))
                        ((integerp x) (unless (fixnump x) (throw 'too-large nil)))
                        ((symbolp x) (cl-decf left (string-bytes (symbol-name x))))
                        (t (mapc #'walk x)))
                  (when (< left 0) (throw 'too-large nil))))
      (catch 'too-large (walk datum) t))))

(cl-defun lispm-rmr-submit (name job input &key (owner 0) context parent dependencies
                                 (priority 0) (timeout 60) (cost 1) on-result)
  "Queue JOB with INPUT on NAME.  Return a process-unique managed ID.
PARENT groups cancellation.  DEPENDENCIES name earlier IDs of this owner.
ON-RESULT receives KIND and VALUE as in lispm-kernel-submit."
  (let ((s (lispm-rmr--get name)) (now (float-time)) waiting failed)
    (lispm-rmr--check (not (or (lispm-rmr-s-draining s) (memq (lispm-rmr-s-state s) '(open stopped))))
                      'unavailable)
    (lispm-rmr--check (< (length (lispm-rmr-s-active s)) (lispm-rmr-s-capacity s)) 'capacity)
    (lispm-rmr--check
     (and (natnump owner) (<= owner 2147483647) (integerp priority) (<= -100 priority 100)
          (integerp cost) (<= 1 cost (lispm-rmr-s-budget s))
          (numberp timeout) (< 0 timeout 86401) (symbolp job)
          (or (not context) (and (stringp context) (<= (length context) 128)))
          (or (not on-result) (functionp on-result))
          (proper-list-p dependencies) (<= (length dependencies) 64)
          (lispm-kernel--wire-p job) (lispm-kernel--wire-p input)
          (lispm-rmr--fits-p input)) 'invalid-task)
    (when parent
      (let ((p (lispm-rmr--find (lispm-rmr-s-active s) parent)))
        (lispm-rmr--check (and p (eql owner (plist-get p :owner))
                              (not (eq (plist-get p :state) 'cancelling))) 'invalid-parent)))
    (dolist (id dependencies)
      (let* ((active (lispm-rmr--find (lispm-rmr-s-active s) id))
             (prior (or active (lispm-rmr--find (lispm-rmr-s-history s) id))))
        (lispm-rmr--check (and prior (eql owner (plist-get prior :owner))) 'invalid-dependency)
        (cond (active (cl-pushnew id waiting))
              ((not (eq (plist-get prior :state) 'success)) (setq failed t)))))
    (let ((task (list :id (cl-incf lispm-rmr--serial) :job job :owner owner :context context
                      :parent parent :dependencies (copy-sequence dependencies)
                      :priority priority :submitted now :deadline (+ now timeout)
                      :state (cond (failed 'blocked-failed) (waiting 'blocked) (t 'queued))
                      :lane (cond ((memq job '(wait scan-sessions read-file-range fetch)) 'io)
                                  ((memq job '(exec llm-stream http-stream)) 'reactor)
                                  (t 'cpu))
                      :cost cost :started nil :request nil :chunks 0
                      :input (lispm-kernel--plain input) :waiting waiting :callback on-result :timer nil)))
      (cl-incf (lispm-rmr-s-accepted s))
      (push task (lispm-rmr-s-active s))
      (setf (plist-get task :timer)
            (run-at-time timeout nil #'lispm-rmr--finish s task 'timeout 'queue))
      (lispm-rmr--wake s)
      (plist-get task :id))))

(defun lispm-rmr-cancel (name id &optional owner)
  "Cancel ID and its active descendants for OWNER, by default zero."
  (let* ((s (lispm-rmr--get name)) (root (lispm-rmr--find (lispm-rmr-s-active s) id))
         (ids (list id)))
    (lispm-rmr--check (and root (eql (or owner 0) (plist-get root :owner))) 'not-owner)
    (dolist (task (reverse (lispm-rmr-s-active s)))
      (when (memq (plist-get task :parent) ids) (push (plist-get task :id) ids)))
    (dolist (key ids)
      (when-let* ((task (lispm-rmr--find (lispm-rmr-s-active s) key)))
        (if (plist-get task :request)
            (progn
              (setf (plist-get task :state) 'cancelling)
              (condition-case err
                  (lispm-kernel-cancel (lispm-rmr-s-runtime s) (plist-get task :request))
                (error (setf (lispm-rmr-s-last-error s) err))))
          (lispm-rmr--finish s task 'cancelled nil))))
    t))

(defun lispm-rmr--clear-alarm (s)
  (when (lispm-rmr-s-alarm s) (cancel-timer (lispm-rmr-s-alarm s)) (setf (lispm-rmr-s-alarm s) nil)))

(defun lispm-rmr--retire (s)
  (lispm-rmr--clear-alarm s)
  (when-let* ((rt (lispm-rmr-s-runtime s)))
    (setf (lispm-kernel-runtime-lifecycle rt) nil (lispm-rmr-s-runtime s) nil)
    (lispm-kernel-quit rt)))

(defun lispm-rmr--failure (s why)
  "Close a broken image.  Already dispatched work is never replayed."
  (let ((old (copy-sequence (lispm-rmr-s-active s))))
    (lispm-rmr--retire s)
    (when (and (lispm-rmr-s-ready-at s) (> (- (float-time) (lispm-rmr-s-ready-at s)) 30))
      (setf (lispm-rmr-s-failures s) 0))
    (setf (lispm-rmr-s-ready-at s) nil (lispm-rmr-s-last-error s) why)
    (cl-incf (lispm-rmr-s-failures s))
    (cond
     ((> (lispm-rmr-s-failures s) (lispm-rmr-s-retries s)) (setf (lispm-rmr-s-state s) 'open))
     (t (setf (lispm-rmr-s-state s) 'backoff
              (lispm-rmr-s-alarm s)
              (run-at-time (min 60 (* (lispm-rmr-s-delay s) (expt 2 (1- (lispm-rmr-s-failures s)))))
                           nil #'lispm-rmr--activate s))))
    (lispm-rmr--event s (lispm-rmr-s-state s))
    (dolist (task old)
      (cond ((plist-get task :started) (lispm-rmr--finish s task 'lost why))
            ((eq (lispm-rmr-s-state s) 'open) (lispm-rmr--finish s task 'rejected 'circuit-open))))
    (when (and (lispm-rmr-s-draining s) (not (lispm-rmr-s-active s)))
      (lispm-rmr-shutdown (lispm-rmr-s-name s)))))

(defun lispm-rmr--observe (s rt event)
  (when (eq rt (lispm-rmr-s-runtime s))
    (if (eq event 'ready)
        (progn
          (lispm-rmr--clear-alarm s)
          (setf (lispm-rmr-s-state s) 'ready (lispm-rmr-s-ready-at s) (float-time))
          (lispm-rmr--event s 'ready)
          (lispm-rmr--wake s))
      (lispm-rmr--failure s (lispm-kernel-why-not-running rt)))))

(defun lispm-rmr--activate (s)
  (when (memq (lispm-rmr-s-state s) '(idle backoff))
    (when (eq (lispm-rmr-s-state s) 'backoff) (cl-incf (lispm-rmr-s-restarts s)))
    (setf (lispm-rmr-s-state s) 'starting (lispm-rmr-s-alarm s) nil)
    (condition-case err
        (let ((rt (lispm-kernel-start (lispm-rmr-s-command s))))
          (setf (lispm-rmr-s-runtime s) rt
                (lispm-kernel-runtime-lifecycle rt) (apply-partially #'lispm-rmr--observe s)
                (lispm-rmr-s-alarm s) (run-at-time 5 nil #'lispm-rmr--failure s 'hello-timeout))
          (when (lispm-kernel-runtime-hello rt) (lispm-rmr--observe s rt 'ready)))
      (error (lispm-rmr--failure s err)))))

(defun lispm-rmr--dispatch (s task now)
  (cancel-timer (plist-get task :timer))
  (setf (plist-get task :timer) nil (plist-get task :started) now
        (plist-get task :state) 'running)
  (condition-case err
      (setf (plist-get task :request)
            (lispm-kernel-submit
             (lispm-rmr-s-runtime s) (plist-get task :job) (plist-get task :input)
             :owner (plist-get task :owner) :priority (plist-get task :priority)
             :timeout (- (plist-get task :deadline) now)
             :on-result
             (lambda (kind value)
               (if (eq kind 'chunk)
                   (progn (cl-incf (plist-get task :chunks))
                          (lispm-rmr--notify s task kind value))
                 ;; The wire reports process completion as success
                 ;; even for a compiler exit code of one.
                 (when (and (eq kind 'success) (eq (plist-get task :job) 'exec)
                            (not (eql 0 (plist-get value :exit))))
                   (setq kind 'failed))
                 (lispm-rmr--finish s task kind value)))))
    (error (setf (lispm-rmr-s-last-error s) err)
           (lispm-rmr--finish s task 'failed err))))

(defun lispm-rmr--score (task now)
  ;; Aging is unbounded.  Urgency is bounded so a stream of deadlines
  ;; cannot indefinitely displace a low-priority job.
  (+ (plist-get task :priority)
     (floor (* 10 (- now (plist-get task :submitted))))
     (if (< (- (plist-get task :deadline) now) 0.25) 25 0)))

(defun lispm-rmr--pump (s)
  "Bound each admission pass. Completion, submission or timeout wakes it."
  (setf (lispm-rmr-s-pump s) nil)
  (let ((now (float-time)) (owners (make-hash-table)) (count 0)
        (io 0) (cost 0) (sent 0) eligible)
    (dolist (task (copy-sequence (lispm-rmr-s-active s)))
      (cond
       ((plist-get task :started)
        (cl-incf count)
        (cl-incf cost (plist-get task :cost))
        (cl-incf (gethash (plist-get task :owner) owners 0))
        (when (memq (plist-get task :lane) '(io reactor)) (cl-incf io)))
       ((eq (plist-get task :state) 'blocked-failed)
        (lispm-rmr--finish s task 'dependency-failed nil))
       ((not (plist-get task :waiting))
        (setf (plist-get task :state) 'queued)
        (push task eligible))))
    (cond
     ((and (not (lispm-rmr-s-active s)) (lispm-rmr-s-draining s))
      (lispm-rmr-shutdown (lispm-rmr-s-name s)))
     ((and eligible (eq (lispm-rmr-s-state s) 'idle)) (lispm-rmr--activate s))
     ((and eligible (eq (lispm-rmr-s-state s) 'ready)
           (lispm-kernel-live-p (lispm-rmr-s-runtime s)))
      (setq eligible (cl-stable-sort eligible #'>
                                     :key (lambda (x) (lispm-rmr--score x now))))
      (while (and eligible (< count (lispm-rmr-s-limit s)) (< sent 8)
                  (eq (lispm-rmr-s-state s) 'ready))
        (let* ((task (pop eligible)) (owner (plist-get task :owner))
               (disk (memq (plist-get task :lane) '(io reactor)))
               (units (plist-get task :cost)) (time (float-time)))
          (cond
           ((not (memq task (lispm-rmr-s-active s))) nil)
           ((>= time (plist-get task :deadline)) (lispm-rmr--finish s task 'timeout 'queue))
           ((or (>= (gethash owner owners 0) (lispm-rmr-s-owner-limit s))
                (and disk (>= io (lispm-rmr-s-io-limit s)))) nil)
           ;; Reserve the remaining budget for the highest eligible task.
           ((> (+ cost units) (lispm-rmr-s-budget s)) (setq eligible nil))
           (t
            (cl-incf sent) (cl-incf count) (cl-incf cost units)
            (cl-incf (gethash owner owners 0))
            (when disk (cl-incf io))
            (lispm-rmr--dispatch s task time)))))
      (when (and eligible (= sent 8)) (lispm-rmr--wake s))))))

(defun lispm-rmr-shutdown (name &optional cancel)
  "Stop admission and drain NAME.  With CANCEL request cancellation first."
  (let ((s (lispm-rmr--get name)))
    (setf (lispm-rmr-s-draining s) t)
    (when cancel
      (dolist (task (copy-sequence (lispm-rmr-s-active s)))
        (when (memq task (lispm-rmr-s-active s))
          (lispm-rmr-cancel name (plist-get task :id) (plist-get task :owner)))))
    (unless (lispm-rmr-s-active s)
      (setf (lispm-rmr-s-state s) 'stopped)
      (when (lispm-rmr-s-pump s) (cancel-timer (lispm-rmr-s-pump s)) (setf (lispm-rmr-s-pump s) nil))
      (lispm-rmr--retire s)
      (lispm-rmr--event s 'stopped))
    (lispm-rmr-s-state s)))

(defun lispm-rmr-reset (name)
  "Explicitly reset a stopped or open service NAME to lazy activation."
  (let ((s (lispm-rmr--get name)))
    (lispm-rmr--check (and (memq (lispm-rmr-s-state s) '(open stopped)) (not (lispm-rmr-s-active s))) 'busy)
    (setf (lispm-rmr-s-state s) 'idle (lispm-rmr-s-draining s) nil (lispm-rmr-s-failures s) 0)))

(defun lispm-rmr-checkpoint (name path)
  "Atomically persist service counters at local PATH, never executable state."
  (let ((s (lispm-rmr--get name)))
    (lispm-rmr--check (and (not (file-remote-p path)) (not (lispm-rmr-s-active s))) 'busy)
    (let ((tmp (make-temp-file (concat path ".tmp-"))))
      (unwind-protect
          (progn
            (write-region (json-encode
                           (list :version 1 :service (symbol-name name)
                                 :accepted (lispm-rmr-s-accepted s) :finished (lispm-rmr-s-finished s)
                                 :restarts (lispm-rmr-s-restarts s))) nil tmp nil 'silent)
            (rename-file tmp path t))
        (when (file-exists-p tmp) (delete-file tmp))))))

(defun lispm-rmr-restore (name path)
  "Restore counters for newly registered NAME from a trusted checkpoint."
  (let ((s (lispm-rmr--get name)))
    (lispm-rmr--check (and (eq 'idle (lispm-rmr-s-state s)) (zerop (lispm-rmr-s-accepted s))
                          (not (file-remote-p path)) (not (file-symlink-p path))
                          (file-regular-p path) (< (file-attribute-size (file-attributes path)) 4096))
                      'invalid-restore)
    (let* ((record (with-temp-buffer
                     (insert-file-contents path)
                     (json-parse-buffer :object-type 'plist)))
           (n (plist-get record :accepted)) (r (plist-get record :restarts)))
      (lispm-rmr--check (and (eql 1 (plist-get record :version))
                            (equal (symbol-name name) (plist-get record :service))
                            (natnump n) (natnump r) (eql n (plist-get record :finished)))
                       'invalid-checkpoint)
      (setf (lispm-rmr-s-accepted s) n (lispm-rmr-s-finished s) n (lispm-rmr-s-restarts s) r))))

(cl-defun lispm-rmr-exec (name program args directory callback
                               &key (owner 0) dependencies parent (priority 0)
                               (timeout 120) (cost 1) context)
  "Run absolute PROGRAM with ARGS under local DIRECTORY on NAME.
Stream chunks to CALLBACK.  Nonzero exits and signals fail dependencies.
Use only trusted commands.  The child inherits the service environment."
  (lispm-rmr--check (and (stringp program) (file-name-absolute-p program)
                         (not (file-remote-p program))
                         (stringp directory) (file-name-absolute-p directory)
                         (not (file-remote-p directory)) (proper-list-p args)
                         (cl-every #'stringp args)) 'invalid-command)
  (lispm-rmr-submit name 'exec
                    (list :program program :args args :cwd directory :env-inherit t
                          :combine-error t :timeout (max 1 (ceiling timeout)))
                    :on-result callback :owner owner :parent parent :context context
                    :dependencies dependencies :priority priority :timeout timeout :cost cost))

(cl-defun lispm-rmr-search (name root pattern callback &key (owner 0) dependencies
                                 (timeout 30) (priority 0) (max-matches 200))
  "Search local directory ROOT in the kernel without walking it in Emacs.
Return a managed task ID.  CALLBACK receives the protocol-1 search result."
  (lispm-rmr--check (and (stringp root) (file-name-absolute-p root)
                         (not (file-remote-p root)) (stringp pattern)
                         (integerp max-matches) (<= 1 max-matches 10000)) 'invalid-search)
  (lispm-rmr-submit name 'search-files
                    (list :files (list (file-name-as-directory root))
                          :pattern pattern :max-file-size 1048576 :max-matches max-matches)
                    :owner owner :dependencies dependencies :timeout timeout
                    :priority priority :on-result callback))

(defun lispm-rmr-probe (name callback)
  "Measure end-to-end availability of NAME without periodic polling.
CALLBACK receives KIND and a plist with latency in milliseconds."
  (let ((start (float-time)))
    (lispm-rmr-submit name 'echo 'health :priority 100 :timeout 2
                      :on-result (lambda (kind value)
                                   (funcall callback kind
                                            (list :reply value :ms (* 1000 (- (float-time) start))))))))

(defun lispm-kernel-rmr-unload-function ()
  "Retire owned processes, even when the library is explicitly unloaded."
  (maphash
   (lambda (_ s)
     (setf (lispm-rmr-s-draining s) t (lispm-rmr-s-state s) 'stopped)
     (when (lispm-rmr-s-pump s) (cancel-timer (lispm-rmr-s-pump s)))
     (lispm-rmr--retire s)
     (dolist (task (copy-sequence (lispm-rmr-s-active s)))
       (lispm-rmr--finish s task 'lost 'unloaded)))
   lispm-rmr--registry)
  (clrhash lispm-rmr--registry)
  nil)


(provide 'lispm-kernel-rmr)
;;; lispm-kernel-rmr.el ends here
