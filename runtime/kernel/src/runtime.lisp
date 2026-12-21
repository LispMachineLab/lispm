;;;; runtime.lisp --- CSP request coordinator, worker channels and credit outbox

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

;; You should have received a copy of the GNU Affero General Public License
;; along with this program.  If not, see <https://www.gnu.org/licenses/>.

;;; CSP concurrency architecture (zero domain mutexes):
;;;
;;;   P_reader ──control-mbox──▶ P_scheduler ──worker-mbox──▶ P_worker (:cpu/:io)
;;;                                   │                            │
;;;                                   └──ctrl──▶ credit-sink ◀─────┴──chunk (4 MiB)
;;;                                                   │
;;;                                                P_writer ──▶ Emacs
;;;
;;; `P_scheduler' is the single sequential owner of admission state, owner
;;; generations, aging priority queues and counters.  Workers never share or
;;; lock scheduler tables: each idle worker announces readiness on
;;; `control-mbox', receives one assigned request on its private `worker-mbox',
;;; runs it with an explicit `cancel-token', and posts `:settled' back.

(in-package #:lispm-kernel)

(defconstant +protocol+ 1
  "The protocol the kernel speaks; Emacs refuses a kernel of another.")

(defparameter *max-requests* 256
  "Requests accepted and not yet answered, at most.")

(defparameter *max-requests-per-owner* 64
  "Requests of one owner accepted and not yet answered, at most.")

(defparameter *max-reactor-slots* 128
  "Concurrent active multiplexed I/O slots handled by P_reactor, at most.")

(defparameter *exec-stream-credit* (* 256 1024)
  "Per-stream in-flight outbox byte budget before pausing reads on that stream.")

(defparameter *outbox-limit* (* 4 1024 1024)
  "Characters of chunks waiting for Emacs, at most, but for one chunk alone.")

(defparameter *max-final-length* (* 4 1024 1024)
  "Characters of one final message, at most: a longer result fails.")

(defparameter *aging-milliseconds* 50
  "How long a queued request waits for its priority to rise by one.")

(defparameter *max-error-length* 2000
  "Characters of the reason a failure gives, at most.")

(defvar *cache-clearers* '()
  "Functions that free what jobs keep between requests, called when Emacs
sends (clear-caches).")

(defvar *background-stoppers* '()
  "Functions that stop lazy process-wide helper threads before image save or REPL teardown.")

;;;; Structured conditions

(define-condition kernel-error (error)
  ((message :initarg :message :reader kernel-error-message :type string))
  (:report (lambda (condition stream)
             (write-string (kernel-error-message condition) stream)))
  (:documentation "Base condition for structured errors signalled by the kernel."))

(define-condition message-error (kernel-error)
  ()
  (:documentation "A wire datum that is not a valid protocol message."))

(define-condition job-error (kernel-error)
  ()
  (:documentation "A domain failure raised by a kernel job."))

(define-condition fetch-error (job-error)
  ()
  (:documentation "A download failure in the fetch job."))

(define-condition exec-error (job-error)
  ()
  (:documentation "A process execution failure in the exec or http-stream job."))

(define-condition regex-error (job-error)
  ()
  (:documentation "An invalid regular expression pattern in search-files."))

(defun signal-kernel-error (type control arguments)
  (error type :message (apply #'format nil control arguments)))

(defun message-error (control &rest arguments)
  "Signal `message-error' formatted with CONTROL and ARGUMENTS."
  (signal-kernel-error 'message-error control arguments))

(defun job-error (control &rest arguments)
  "Signal `job-error' formatted with CONTROL and ARGUMENTS."
  (signal-kernel-error 'job-error control arguments))

(defun fetch-error (control &rest arguments)
  "Signal `fetch-error' formatted with CONTROL and ARGUMENTS."
  (signal-kernel-error 'fetch-error control arguments))

(defun exec-error (control &rest arguments)
  "Signal `exec-error' formatted with CONTROL and ARGUMENTS."
  (signal-kernel-error 'exec-error control arguments))

(defun regex-error (control &rest arguments)
  "Signal `regex-error' formatted with CONTROL and ARGUMENTS."
  (signal-kernel-error 'regex-error control arguments))

;;;; Jobs

(defstruct (job (:constructor make-job (name class function)) (:copier nil))
  (name nil :type keyword :read-only t)
  (class :cpu :type (member :cpu :io :reactor) :read-only t)
  (function #'identity :type function :read-only t))

(defvar *jobs* (make-hash-table :test 'eq)
  "The jobs Emacs may ask for, by name.")

(defmacro define-job ((name &key (class :cpu)) (input) &body body)
  "Define the job NAME, which Emacs asks for as (submit ID NAME INPUT ...).
BODY runs on a worker of CLASS, :cpu, :io or :reactor, with INPUT bound to
the datum Emacs sent, and its value is the result Emacs gets.  It may
`emit' chunks before, and calls `checkpoint' between steps, where a
cancelled request stops.  An error it signals fails the request."
  (let ((keyword (intern (string name) :keyword)))
    `(progn
       (setf (gethash ,keyword *jobs*)
             (make-job ,keyword ,class (lambda (,input)
                                         (declare (ignorable ,input))
                                         ,@body)))
       ',name)))

;;;; Requests and cancellation tokens

(defstruct (request (:constructor make-request
                     (id job input owner generation priority
                      &optional chunk-sink done-sink))
                    (:copier nil))
  (id 0 :type integer :read-only t)
  (job nil :type job :read-only t)
  (input nil :read-only t)
  (owner 0 :type integer :read-only t)
  (generation 0 :type integer :read-only t)
  (priority 0 :type integer :read-only t)
  (chunk-sink nil :type (or null function) :read-only t)
  (done-sink nil :type (or null function) :read-only t)
  ;; RMR policy belongs to the existing request, never a second executor.
  application workload parent dependencies deadline lease (cost 1) (retries 0) expired
  (submitted (get-internal-real-time) :type integer :read-only t)
  ;; Owned exclusively by P_scheduler (:queued -> :running -> :answered).
  (state :queued :type (member :queued :running :answered))
  ;; Broadcast CSP cancellation channel shared between P_scheduler and P_worker.
  (token (make-cancel-token :name "request-cancel") :type cancel-token :read-only t))

(defun request-cancelled (request)
  "Return true when REQUEST's cancellation token has fired."
  (cancelled-p (request-token request)))

(defun (setf request-cancelled) (value request)
  "Fire REQUEST's cancellation token when VALUE is non-nil."
  (when value
    (cancel! (request-token request)))
  (and value t))

(defvar *request* nil
  "The request this worker currently executes, or nil.")

(defun current-cancel-token ()
  "Return the active `cancel-token' of the current request, or nil."
  (let ((request *request*))
    (and request (request-token request))))

(defun checkpoint ()
  "Stop the current request here when its cancellation token has fired.
Outside a request it does nothing."
  (let ((request *request*))
    (when (and request (cancelled-p (request-token request)))
      (throw 'cancelled nil))))

;;;; Outbox compatibility accessors over `credit-sink'

(declaim (inline outbox-waiting outbox-peak))

(defun outbox-waiting (outbox)
  "Return bytes of chunk output currently buffered in OUTBOX."
  (credit-sink-waiting outbox))

(defun outbox-peak (outbox)
  "Return peak bytes of chunk output buffered in OUTBOX."
  (credit-sink-peak outbox))

;;;; Priority work queues (owned solely by P_scheduler, lock-free by single ownership)

;;; Invariant: (= (work-queue-count q) (length (work-queue-head q)))
;;;            and (eq (work-queue-tail q) (last (work-queue-head q))).
(defstruct (work-queue (:constructor make-work-queue ()) (:copier nil))
  "A FIFO queue of requests supporting O(1) enqueue and aging-priority pop."
  (head '() :type list)
  (tail '() :type list)
  (count 0 :type (integer 0)))

(defun work-queue-push (wq request)
  "Append REQUEST to the tail of WQ in O(1) time."
  (let ((cell (list request)))
    (if (work-queue-tail wq)
        (setf (cdr (work-queue-tail wq)) cell)
        (setf (work-queue-head wq) cell))
    (setf (work-queue-tail wq) cell)
    (incf (work-queue-count wq))
    request))

(defun work-queue-remove (wq target)
  "Remove TARGET from WQ if present; return true when removed."
  (loop with prev = nil
        for cell on (work-queue-head wq)
        when (eq (car cell) target)
          do (if prev
                 (setf (cdr prev) (cdr cell))
                 (setf (work-queue-head wq) (cdr cell)))
             (when (null (cdr cell))
               (setf (work-queue-tail wq) prev))
             (decf (work-queue-count wq))
             (return t)
        do (setf prev cell)))

(defun effective-priority (request now)
  "Return REQUEST's priority at NOW, raised by how long it has waited."
  (+ (request-priority request)
     (case (request-workload request)
       (:interactive 20) (:foreground 10) ((:index :maintenance) -10) (otherwise 0))
     (if (and (request-deadline request)
              (<= (- (request-deadline request) now)
                  (ceiling internal-time-units-per-second 10))) 10 0)
     (floor (* (- now (request-submitted request)) 1000)
            (* *aging-milliseconds* internal-time-units-per-second))))

(defun work-queue-take-best (wq now)
  "Unlink and return the highest effective-priority request in WQ at NOW,
ties broken by oldest arrival."
  (let ((head (work-queue-head wq)))
    (when head
      (let* ((best-cell head)
             (best-prev nil)
             (best-priority (effective-priority (car head) now)))
        (loop for prev = head then cell
              for cell = (cdr head) then (cdr cell)
              while cell
              do (let ((priority (effective-priority (car cell) now)))
                   (when (> priority best-priority)
                     (setf best-cell cell
                           best-prev prev
                           best-priority priority))))
        (if best-prev
            (setf (cdr best-prev) (cdr best-cell))
            (setf (work-queue-head wq) (cdr best-cell)))
        (when (null (cdr best-cell))
          (setf (work-queue-tail wq) best-prev))
        (decf (work-queue-count wq))
        (car best-cell)))))

;;;; Formatting outcomes for the wire

(defun condition-text (condition)
  "Return what CONDITION says, at most `*max-error-length*' characters."
  (let ((text (handler-case (let ((*print-length* 16) (*print-level* 4) (*print-readably* nil))
                              (princ-to-string condition))
                (error () (string (type-of condition))))))
    (if (> (length text) *max-error-length*)
        (subseq text 0 *max-error-length*)
        text)))

(defun final-message (request status value)
  "Return REQUEST's final message, (done ID STATUS VALUE).
A VALUE that cannot be sent, or is too long, fails the request instead."
  (let* ((id (request-id request))
         (text (handler-case (message-string (list 'done id status value))
                 (wire-error (condition)
                   (message-string
                    (list 'done id 'failed
                          (format nil "The result cannot be sent to Emacs: ~A"
                                  (condition-text condition))))))))
    (if (> (length text) *max-final-length*)
        (message-string (list 'done id 'failed "The result is too long to send to Emacs"))
        text)))

;;;; Kernel handle and P_scheduler private state

(defstruct (reactor-handle (:constructor make-reactor-handle
                            (thread submit-fn stop-fn &optional (wake-fn #'identity)))
                           (:copier nil))
  "Handle to the CSP multiplexed I/O reactor process `P_reactor'."
  (thread nil :read-only t)
  (submit-fn #'identity :type function :read-only t)
  (stop-fn #'identity :type function :read-only t)
  (wake-fn #'identity :type function :read-only t))

(defvar *reactor-starter* nil
  "Function (KERNEL) returning a `reactor-handle', installed by `reactor.lisp'.")

(defstruct (agent-manager-handle
            (:constructor make-agent-manager-handle
             (thread send-fn stop-fn snapshot-fn list-fn))
            (:copier nil))
  "Handle to the CSP agent control-plane actor `P_agents'."
  (thread nil :read-only t)
  (send-fn #'identity :type function :read-only t)
  (stop-fn #'identity :type function :read-only t)
  (snapshot-fn #'identity :type function :read-only t)
  (list-fn #'identity :type function :read-only t))

(defvar *agent-manager-starter* nil
  "Function (KERNEL) returning an `agent-manager-handle', installed by `agent.lisp'.")

(defstruct (epoch-counter (:constructor make-epoch-counter ()) (:copier nil))
  "Atomic counter cell for monotonic kernel epochs."
  (value 0 :type sb-ext:word))

(defvar *kernel-epoch-counter* (make-epoch-counter)
  "Process-wide counter distinguishing kernel restarts within the same second.")

(defun next-kernel-epoch ()
  "Return a fresh monotonic integer epoch for a newly started kernel."
  (let ((n (1+ (sb-ext:atomic-incf (epoch-counter-value *kernel-epoch-counter*)))))
    (+ (* (get-universal-time) 1048576)
       (mod n 1048576))))

(defstruct (kernel (:constructor make-kernel (control outbox subworkers)) (:copier nil))
  "Handle to a running CSP kernel process network."
  (epoch (next-kernel-epoch) :type integer :read-only t)
  (control nil :type mbox :read-only t)
  (outbox nil :type credit-sink :read-only t)
  (subworkers nil :type work-group :read-only t)
  (reactor nil :type (or null reactor-handle))
  (agents nil :type (or null agent-manager-handle))
  (scheduler nil)
  (writer nil)
  (pool-sizes (make-hash-table :test #'eq))
  (workers '() :type list)
  (started (get-internal-real-time) :type integer :read-only t)
  ;; Bit 0 is 1 while open; upper bits count in-flight `post-control' callers.
  (control-state 1 :type sb-ext:word)
  (closed (make-cancel-token :name "kernel-closed") :type cancel-token :read-only t)
  (final-stats '() :type list))

(defstruct (scheduler-state (:constructor make-scheduler-state
                             (total-workers reactor-live reactor-limit))
                            (:copier nil))
  "Mutable scheduling tables owned exclusively by the sequential P_scheduler process."
  (cpu-queue (make-work-queue) :type work-queue :read-only t)
  (io-queue (make-work-queue) :type work-queue :read-only t)
  (reactor-queue (make-work-queue) :type work-queue :read-only t)
  (idle-cpu '() :type list)
  (idle-io '() :type list)
  (reactor-active 0 :type (integer 0))
  (reactor-limit nil :type (or null (integer 1)) :read-only t)
  (reactor-live nil :type boolean)
  (requests (make-hash-table) :read-only t)
  (generations (make-hash-table) :read-only t)
  (app-cost (make-hash-table :test #'equal))
  (app-live (make-hash-table :test #'equal))
  (owner-live (make-hash-table))
  (loss-times nil) (offline nil)
  (assigned (make-hash-table :test #'eq))
  (blocked nil) (timed nil) (credits 0)
  (queue-ticks 0) (dispatches 0) (max-queue-ticks 0)
  (recent (make-hash-table)) (ring (make-array 512 :initial-element nil)) (cursor 0)
  (owner-counts (make-hash-table) :read-only t)
  (counts (make-hash-table :test 'eq) :read-only t)
  (live-workers total-workers :type (integer 0))
  (closing nil :type boolean)
  (shutdown-gate nil))

(defvar *kernel* nil
  "The kernel this process runs for Emacs.")

(declaim (ftype (function () null) checkpoint)
         (ftype (function () (or null cancel-token)) current-cancel-token)
         (ftype (function (t) t) emit)
         (ftype (function (function &key (:cpu-workers (integer 0))
                                    (:io-workers (integer 0))
                                    (:subworkers (integer 0))
                                    (:reactor-slots (or null (integer 1))))
                          kernel)
                start-kernel)
         (ftype (function (kernel &key (:timeout (or null real))) kernel) stop-kernel)
         (ftype (function () null) stop-background-helpers)
         (ftype (function (kernel) list) kernel-stats)
         (ftype (function (function list &key (:threads (integer 1))) list) parallel-map)
         (ftype (function (kernel t) t) handle-message)
         (ftype (function (kernel string) t) handle-line))

;;;; Pure/single-owner scheduler transitions

(defun state-queue (state class)
  (ecase class
    (:cpu (scheduler-state-cpu-queue state))
    (:io (scheduler-state-io-queue state))
    (:reactor (scheduler-state-reactor-queue state))))

(defun state-queued-count (state)
  (+ (work-queue-count (scheduler-state-cpu-queue state))
     (work-queue-count (scheduler-state-io-queue state))
     (work-queue-count (scheduler-state-reactor-queue state))))

(defun effective-reactor-limit (state)
  "Return the maximum concurrent reactor slots permitted in STATE."
  (or (scheduler-state-reactor-limit state) *max-reactor-slots*))

(defun pop-idle-worker (state class)
  (ecase class
    (:cpu (pop (scheduler-state-idle-cpu state)))
    (:io (pop (scheduler-state-idle-io state)))))

(defun push-idle-worker (state class worker-mbox)
  (ecase class
    (:cpu (push worker-mbox (scheduler-state-idle-cpu state)))
    (:io (push worker-mbox (scheduler-state-idle-io state)))))

(defun tally-state (state what &optional (amount 1))
  (incf (gethash what (scheduler-state-counts state) 0) amount))

(defvar *audit-epoch* nil)
(defvar *rmr-audit* nil)
(defvar *rmr-audit-thread* nil)

(defun rmr-setting (name default maximum)
  (let ((raw (sb-ext:posix-getenv name)))
    (or (and raw (ignore-errors (let ((value (parse-integer raw)))
                                 (and (<= 1 value maximum) value)))) default)))

(defun audit-writer (mailbox path)
  "Rotate on the writer thread. One path must belong to one kernel."
  (let ((limit (* 1024 (rmr-setting "LISPM_AUDIT_KB" 4096 65536)))
        (sync (equal "sync" (sb-ext:posix-getenv "LISPM_AUDIT_MODE"))))
    (handler-case
        (loop
          (with-open-file (stream path :direction :output :if-exists :append
                                       :if-does-not-exist :create)
            (loop for record = (sb-concurrency:receive-message mailbox)
                  until (eq record :stop)
                  do (format stream "~{~A~^ ~}~%" record)
                     (when (or sync (zerop (sb-concurrency:mailbox-count mailbox)))
                       (finish-output stream))
                     (when sync (sb-posix:fsync (sb-sys:fd-stream-fd stream)))
                     (when (>= (file-position stream) limit) (return))
                  finally (return-from audit-writer nil)))
          (sb-posix:rename (namestring path) (concatenate 'string (namestring path) ".1")))
      (error (err) (format *error-output* "RMR audit stopped: ~A~%" err)))))

(defun audit-event (state request event)
  (when *rmr-audit*
    (if (and *rmr-audit-thread* (sb-thread:thread-alive-p *rmr-audit-thread*)
             (< (sb-concurrency:mailbox-count *rmr-audit*) 1024))
        (sb-concurrency:send-message
         *rmr-audit* (list 3 (get-universal-time) (sb-posix:getpid) *audit-epoch*
                           (request-id request) (request-owner request)
                           (request-generation request) (job-name (request-job request))
                           (request-parent request) (request-cost request) event
                           (request-application request) (request-workload request)
                           (request-priority request) (request-retries request)
                           (copy-list (request-dependencies request))))
        (tally-state state 'audit-dropped))))

(defun rmr-links (state id owner generation application links)
  "Validate only backward edges to admitted tasks. No graph mutation after admission."
  (let ((pending nil))
    (dolist (link links)
      (let ((active (gethash link (scheduler-state-requests state)))
            (record (gethash link (scheduler-state-recent state))))
        (cond ((>= link id) (return-from rmr-links (values nil 'cycle)))
              (active
               (unless (and (equal application (request-application active))
                            (= owner (request-owner active))
                            (= generation (request-generation active)))
                 (return-from rmr-links (values nil 'foreign-task)))
               (pushnew link pending))
              ((or (null record) (not (equal application (fourth record)))
                   (/= owner (first record)) (/= generation (second record)))
               (return-from rmr-links (values nil 'unknown-task)))
              ((not (third record))
               (return-from rmr-links (values nil 'dependency-failed))))))
    (values pending nil)))

(defun rmr-record (state request ok)
  ;; Keep only identity and outcome. Never keep an input, callback or result.
  (let* ((index (scheduler-state-cursor state))
         (ring (scheduler-state-ring state))
         (old (aref ring index))
         (table (scheduler-state-recent state))
         (id (request-id request)))
    (when (gethash id table)
      (setf (aref ring (position id ring)) nil))
    (when old (remhash old table))
    (setf (aref ring index) id
          (scheduler-state-cursor state) (mod (1+ index) (length ring))
          (gethash id table) (list (request-owner request) (request-generation request) ok
                                         (request-application request)))))

(defun release-counter (table key amount)
  (when (<= (decf (gethash key table) amount) 0) (remhash key table)))

(defun forget-request (state request)
  "Release REQUEST from STATE's admission tables."
  (decf (scheduler-state-credits state) (request-cost request))
  (when (request-deadline request)
    (setf (scheduler-state-timed state) (delete request (scheduler-state-timed state))))
  (setf (scheduler-state-blocked state) (delete request (scheduler-state-blocked state)))
  (remhash (request-id request) (scheduler-state-requests state))
  (let ((owner (request-owner request))
        (counts (scheduler-state-owner-counts state)))
    (if (<= (gethash owner counts 0) 1)
        (remhash owner counts)
        (decf (gethash owner counts)))))

;; Session-local advisory locks on pre-created files. No blocking lock
;; acquisition, no broker round trip, no lock upgrade. Darwin flock constants.
(defvar *iv-pool* nil)
(defvar *iv-role* nil)
(defvar *iv-retry* nil)
(defvar *iv-held* nil)
(sb-alien:define-alien-routine ("flock" iv-flock) sb-alien:int
  (fd sb-alien:int) (flags sb-alien:int))

(defun iv-release (request)
  (when (request-lease request)
    (let ((fd (request-lease request)))
      (remhash fd *iv-held*)
      (setf (request-lease request) nil)
      (sb-posix:close fd))))

(defun iv-reserve (request)
  (when *iv-pool*
    (loop for index in (cond ((equal *iv-role* "broker") '(0 3 4 5 6 7))
                             ((equal *iv-role* "applications") '(3 4 5 6 7))
                             (t '(1 2 3 4 5 6 7)))
          for path = (format nil "~A/~D" *iv-pool* index)
          do (handler-case
                 (let ((fd (sb-posix:open path sb-posix:o-rdwr)))
                   (unwind-protect
                        (progn
                          (sb-posix:fcntl fd sb-posix:f-setfd 1)
                          (when (zerop (iv-flock fd 6))
                            (setf (gethash fd *iv-held*) index
                                  (request-lease request) fd)
                            (return-from iv-reserve request)))
                     (unless (request-lease request) (sb-posix:close fd))))
               (sb-posix:syscall-error () nil)))
    ;; If the supervisor is gone, keep the compatibility editor operational.
    (when (probe-file *iv-pool*)
      (setf *iv-retry* t)
      (return-from iv-reserve nil)))
  request)

(defun settle-request (state outbox request status value)
  "Finalize REQUEST in STATE and post its outcome to `done-sink' or OUTBOX."
  (unless (eq (request-state request) :answered)
    (when (cancelled-p (request-token request))
      (setf status 'cancelled value nil))
    (iv-release request)
    (when (request-expired request) (setf status 'timeout value nil))
    (when (request-application request)
      (release-counter (scheduler-state-app-cost state) (request-application request) (request-cost request))
      (when (eq :running (request-state request))
        (release-counter (scheduler-state-app-live state) (request-application request) 1)
        (release-counter (scheduler-state-owner-live state) (request-owner request) 1)))
    (setf (request-state request) :answered)
    (forget-request state request)
    (tally-state state status)
    (audit-event state request
                 (if (and (eq status 'success) (eq (job-name (request-job request)) :exec)
                          (not (eql 0 (getf value :exit))))
                     'exit-failed status))
    (let ((done-sink (request-done-sink request)))
      (if done-sink
          (handler-case (funcall done-sink status value)
            (serious-condition () nil))
          (credit-sink-put-control outbox (final-message request status value))))
    (let ((ok (and (eq status 'success)
                   (or (not (eq (job-name (request-job request)) :exec))
                       (eql 0 (getf value :exit))))))
      (rmr-record state request ok)
      (dolist (child (copy-list (scheduler-state-blocked state)))
        (when (and (eq :queued (request-state child))
                   (member (request-id request) (request-dependencies child)))
          (if (or (not ok) (scheduler-state-closing state))
              (settle-request state outbox child 'failed 'dependency-failed)
              (unless (setf (request-dependencies child)
                            (remove (request-id request) (request-dependencies child)))
                (setf (scheduler-state-blocked state)
                      (delete child (scheduler-state-blocked state)))
                (work-queue-push (state-queue state (job-class (request-job child))) child))))))))

(defun cancel-in-state (state outbox request)
  "Signal REQUEST's cancel token; if still queued, settle it immediately."
  (cancel! (request-token request))
  (when (eq (request-state request) :queued)
    (work-queue-remove (state-queue state (job-class (request-job request))) request)
    (settle-request state outbox request 'cancelled nil)))

(defun supersede-in-state (state outbox owner generation)
  "Advance OWNER to GENERATION in STATE, cancelling all older requests."
  (when (> generation (gethash owner (scheduler-state-generations state) 0))
    (setf (gethash owner (scheduler-state-generations state)) generation)
    (let ((older (loop for request being the hash-values of (scheduler-state-requests state)
                       when (and (= (request-owner request) owner)
                                 (< (request-generation request) generation))
                         collect request)))
      (dolist (request older)
        (cancel-in-state state outbox request)))))

(defun reject-in-state (state outbox id reason &optional done-sink)
  (tally-state state 'rejected)
  (if done-sink
      (handler-case (funcall done-sink 'rejected reason)
        (serious-condition () nil))
      (credit-sink-put-control outbox (message-string (list 'done id 'rejected reason)))))

(defvar *app-budget* 32)
(defvar *heap-watermark* (* 512 1024 1024))
(defvar *loss-limit* 3)

(defun governor-pressure-p (state)
  (or (> (scheduler-state-credits state) (floor (* 3 *max-requests*) 4))
      (> (sb-kernel:dynamic-usage) *heap-watermark*)))

(defun governor-ready-p (state request pressure)
  (let ((app (request-application request)))
    (or (null app)
        (let* ((kind (request-workload request))
               (limit (case kind
                        (:interactive 8) (:foreground 6) (:io 4)
                        ((:agent :compute) 2) (otherwise 1))))
          (and (< (gethash app (scheduler-state-app-live state) 0)
                  (if (and pressure (not (member kind '(:foreground :interactive)))) 1 limit))
               (< (gethash (request-owner request) (scheduler-state-owner-live state) 0) 8))))))

(defun take-local-runnable (state queue)
  ;; Never let a throttled head stall another application.
  (let ((now (get-internal-real-time)))
    (if (zerop (hash-table-count (scheduler-state-app-cost state)))
        (work-queue-take-best queue now)
        (let ((pressure (governor-pressure-p state)) best score)
          (dolist (r (work-queue-head queue))
            (when (governor-ready-p state r pressure)
              (let ((rank (effective-priority r now)))
                (when (or (null best) (> rank score)) (setf best r score rank)))))
          (when best (work-queue-remove queue best))
          best))))

(defun take-runnable (state queue)
  (let ((best (take-local-runnable state queue)))
    (when best
      (if (iv-reserve best) best
          (progn (work-queue-push queue best) nil)))))

(defun mark-dispatched (state request)
  (when (request-application request)
    (incf (gethash (request-application request) (scheduler-state-app-live state) 0))
    (incf (gethash (request-owner request) (scheduler-state-owner-live state) 0)))
  (let ((ticks (- (get-internal-real-time) (request-submitted request))))
    (incf (scheduler-state-dispatches state))
    (incf (scheduler-state-queue-ticks state) ticks)
    (setf (scheduler-state-max-queue-ticks state) (max ticks (scheduler-state-max-queue-ticks state))
          (request-state request) :running)))

(defun dispatch-reactor (kernel state)
  "Dispatch queued `:reactor' requests in KERNEL up to STATE's active slot limit."
  (let ((reactor (kernel-reactor kernel))
        (wq (scheduler-state-reactor-queue state))
        (limit (effective-reactor-limit state)))
    (when (and reactor (not (scheduler-state-closing state)))
      (loop while (and (work-queue-head wq)
                       (< (scheduler-state-reactor-active state) limit))
            do (let ((best (take-runnable state wq)))
                 (unless best (return))
                 (mark-dispatched state best)
                 (incf (scheduler-state-reactor-active state))
                 (funcall (reactor-handle-submit-fn reactor) best))))))

(defun dispatch-worker-class (state class)
  "Match queued requests of worker CLASS (:cpu or :io) with idle workers."
  (let ((wq (state-queue state class)))
    (loop while (and (work-queue-head wq)
                     (ecase class
                       (:cpu (scheduler-state-idle-cpu state))
                       (:io (scheduler-state-idle-io state))))
          do (let* ((best (take-runnable state wq))
                    (worker-mbox (and best (pop-idle-worker state class))))
               (unless best (return))
               (mark-dispatched state best)
               (setf (gethash worker-mbox (scheduler-state-assigned state)) best)
               (mbox-send worker-mbox best)))))

(defun dispatch-class (kernel state class)
  "Dispatch queued requests of CLASS in KERNEL and STATE."
  (if (eq class :reactor)
      (dispatch-reactor kernel state)
      (dispatch-worker-class state class)))

(defun submit-in-state (kernel state outbox id name input owner generation priority
                        &optional chunk-sink done-sink parent dependencies ttl (cost 1) (retries 0)
                          application workload)
  "Evaluate admission for request ID in STATE and enqueue or dispatch it."
  (let* ((job (gethash name *jobs*))
         (requests (scheduler-state-requests state))
         (reason (cond ((scheduler-state-closing state) 'closed)
                       ((gethash id requests) 'duplicate)
                       ((and (or parent dependencies ttl (> cost 1) (plusp retries))
                             (gethash id (scheduler-state-recent state))) 'duplicate)
                       ((> (+ cost (scheduler-state-credits state)) *max-requests*) 'capacity)
                       ((and (plusp retries) (not (member name '(:echo :read-file-range))))
                        'unsafe-retry)
                       ((and application
                             (> (+ cost (gethash application (scheduler-state-app-cost state) 0))
                                *app-budget*)) 'application-budget)
                       ((null job) 'unknown-job)
                       ((member (job-class job) (scheduler-state-offline state)) 'pool-offline)
                       ((< generation (gethash owner (scheduler-state-generations state) 0))
                        'stale))))
    (unless reason
      (multiple-value-setq (dependencies reason)
        (rmr-links state id owner generation application (if parent (cons parent dependencies) dependencies))))
    (unless reason
      (supersede-in-state state outbox owner generation)
      (setf reason
            (cond ((>= (hash-table-count requests) *max-requests*) 'capacity)
                  ((>= (gethash owner (scheduler-state-owner-counts state) 0)
                       *max-requests-per-owner*)
                   'capacity))))
    (if reason
        (reject-in-state state outbox id reason done-sink)
        (let ((request (make-request id job input owner generation priority chunk-sink done-sink))
              (class (job-class job)))
          (setf (gethash id requests) request
                (request-application request) application
                (request-workload request) workload
                (request-parent request) parent
                (request-dependencies request) dependencies
                (request-cost request) cost
                (request-retries request) retries)
          (when application
            (incf (gethash application (scheduler-state-app-cost state) 0) cost))
          (incf (scheduler-state-credits state) cost)
          (when ttl
            (setf (request-deadline request)
                  (+ (request-submitted request) (ceiling (* ttl internal-time-units-per-second) 1000)))
            (setf (scheduler-state-timed state)
                  (merge 'list (scheduler-state-timed state) (list request) #'< :key #'request-deadline)))
          (incf (gethash owner (scheduler-state-owner-counts state) 0))
          (tally-state state 'accepted)
          (audit-event state request 'accepted)
          (if dependencies
              (push request (scheduler-state-blocked state))
              (work-queue-push (state-queue state class) request))
          (setf (gethash 'peak-queued (scheduler-state-counts state))
                (max (gethash 'peak-queued (scheduler-state-counts state) 0)
                     (state-queued-count state)))
          (dispatch-class kernel state class)))))

(defun snapshot-stats (kernel state)
  "Build the stats plist from KERNEL and single-owner STATE."
  (let ((outbox (kernel-outbox kernel))
        (counts (scheduler-state-counts state)))
    (flet ((count-of (what) (gethash what counts 0)))
      (list :requests (hash-table-count (scheduler-state-requests state))
            :queued (state-queued-count state)
            :session-active (if *iv-held* (hash-table-count *iv-held*) 0)
            :application-budget *app-budget*
            :applications (hash-table-count (scheduler-state-app-cost state))
            :pressure (and (governor-pressure-p state) t)
            :restart-limit *loss-limit*
            :offline-pools (copy-list (scheduler-state-offline state))
            :blocked (length (scheduler-state-blocked state))
            :audit-dropped (count-of 'audit-dropped)
            :cpu-us (floor (* 1000000 (get-internal-run-time)) internal-time-units-per-second)
            :dispatches (scheduler-state-dispatches state)
            :queue-us (floor (* 1000000 (scheduler-state-queue-ticks state)) internal-time-units-per-second)
            :max-queue-us (floor (* 1000000 (scheduler-state-max-queue-ticks state)) internal-time-units-per-second)
            :credits (scheduler-state-credits state)
            :worker-losses (count-of 'worker-lost)
            :worker-restarts (count-of 'worker-restarted)
            :active-workers (hash-table-count (scheduler-state-assigned state))
            :timeouts (count-of 'timeout)
            :reactor-active (scheduler-state-reactor-active state)
            :accepted (count-of 'accepted)
            :rejected (count-of 'rejected)
            :success (count-of 'success)
            :failed (count-of 'failed)
            :cancelled (+ (count-of 'cancelled) (count-of 'timeout))
            :peak-queued (count-of 'peak-queued)
            :outbox (outbox-waiting outbox)
            :outbox-peak (outbox-peak outbox)
            :heap (sb-kernel:dynamic-usage)
            :gc-milliseconds (floor (* sb-ext:*gc-run-time* 1000) internal-time-units-per-second)
            :uptime-milliseconds (floor (* (- (get-internal-real-time) (kernel-started kernel)) 1000)
                                        internal-time-units-per-second)))))

(defun initiate-shutdown (kernel state outbox gate)
  "Transition STATE into closing mode, cancelling queued and running requests."
  (setf (scheduler-state-closing state) t
        (scheduler-state-shutdown-gate state) gate)
  (let ((active (loop for request being the hash-values of (scheduler-state-requests state)
                      collect request)))
    (dolist (request active)
      (cancel-in-state state outbox request)))
  (dolist (worker-mbox (scheduler-state-idle-cpu state))
    (mbox-send worker-mbox :stop)
    (decf (scheduler-state-live-workers state)))
  (dolist (worker-mbox (scheduler-state-idle-io state))
    (mbox-send worker-mbox :stop)
    (decf (scheduler-state-live-workers state)))
  (setf (scheduler-state-idle-cpu state) '()
        (scheduler-state-idle-io state) '())
  (let ((reactor (kernel-reactor kernel)))
    (when reactor
      (funcall (reactor-handle-stop-fn reactor)))))

(declaim (ftype (function (t t) t) worker-loop))

(defun replace-worker (kernel state class inbox thread)
  "Resolve the scheduler's last assignment even if the worker died before receipt."
  (tally-state state 'worker-lost)
  (let ((now (get-internal-real-time)))
    (setf (scheduler-state-loss-times state)
          (cons now (remove-if (lambda (stamp)
                                 (> (- now stamp) (* 60 internal-time-units-per-second)))
                               (scheduler-state-loss-times state)))))
  (let* ((assigned (scheduler-state-assigned state))
         (request (gethash inbox assigned))
         (idle (or (member inbox (scheduler-state-idle-cpu state))
                   (member inbox (scheduler-state-idle-io state)))))
    (setf (scheduler-state-idle-cpu state) (delete inbox (scheduler-state-idle-cpu state))
          (scheduler-state-idle-io state) (delete inbox (scheduler-state-idle-io state)))
    (when request
      (remhash inbox assigned)
      (settle-request state (kernel-outbox kernel) request 'failed 'worker-lost))
    (cond ((scheduler-state-closing state)
           (when (or request idle) (decf (scheduler-state-live-workers state))))
          (t
           (let ((replacement
                   (and (<= (length (scheduler-state-loss-times state)) *loss-limit*)
                        (handler-case
                            (sb-thread:make-thread #'worker-loop :arguments (list kernel class)
                                                   :name (format nil "lispm-kernel replacement ~A" class))
                          (error (err)
                            (format *error-output* "Cannot restart worker: ~A~%" err)
                            nil)))))
             (if replacement
                 (progn
                   (tally-state state 'worker-restarted)
                   (setf (kernel-workers kernel)
                         (substitute replacement thread (kernel-workers kernel))))
                 (progn
                   (decf (scheduler-state-live-workers state))
                   ;; No further dispatch is possible if the last worker has gone.
                   (when (zerop (decf (gethash class (kernel-pool-sizes kernel))))
                     (pushnew class (scheduler-state-offline state))
                     (dolist (queued (loop for r being the hash-values of (scheduler-state-requests state)
                                           when (and (eq :queued (request-state r))
                                                     (eq class (job-class (request-job r)))) collect r))
                       (work-queue-remove (state-queue state class) queued)
                       (settle-request state (kernel-outbox kernel) queued 'failed 'pool-offline)))
                   (format *error-output* "Worker restart circuit open for ~A~%" class))))))))

(defun scheduler-step (kernel state event)
  "Process one CSP control EVENT in `P_scheduler'."
  (let ((outbox (kernel-outbox kernel)))
    (ecase (first event)
      (:worker-lost (apply #'replace-worker kernel state (rest event)))
      (:worker-ready
       (destructuring-bind (class worker-mbox) (rest event)
         (if (scheduler-state-closing state)
             (progn
               (mbox-send worker-mbox :stop)
               (decf (scheduler-state-live-workers state)))
             (progn
               (push-idle-worker state class worker-mbox)
               (dispatch-worker-class state class)))))
      (:settled
       (destructuring-bind (request status value &optional inbox) (rest event)
         (when inbox (remhash inbox (scheduler-state-assigned state)))
         (settle-request state outbox request status value)))
      (:reactor-settled
       (destructuring-bind (request status value) (rest event)
         (decf (scheduler-state-reactor-active state))
         (settle-request state outbox request status value)
         (dispatch-reactor kernel state)))
      (:reactor-stopped
       (setf (scheduler-state-reactor-live state) nil))
      (:submit
       (destructuring-bind (id name input owner generation priority &rest policy) (rest event)
         (apply #'submit-in-state kernel state outbox id name input owner generation priority
                nil nil policy)))
      (:submit-internal
       (destructuring-bind (id name input owner generation priority chunk-sink done-sink)
           (rest event)
         (submit-in-state kernel state outbox id name input owner generation priority
                          chunk-sink done-sink)))
      (:cancel
       (let ((request (gethash (second event) (scheduler-state-requests state))))
         (when request
           (cancel-in-state state outbox request))))
      (:supersede
       (destructuring-bind (owner generation) (rest event)
         (supersede-in-state state outbox owner generation)))
      (:malformed
       (destructuring-bind (id error-text) (rest event)
         (credit-sink-put-control outbox (message-string (list 'protocol-error error-text)))
         (when (and id (not (gethash id (scheduler-state-requests state))))
           (reject-in-state state outbox id 'malformed))))
      (:rmr-tasks
       (let ((rows
               (loop for r being the hash-values of (scheduler-state-requests state)
                     collect (list :id (request-id r) :owner (request-owner r)
                                   :generation (request-generation r) :application (request-application r)
                                   :job (job-name (request-job r)) :workload (request-workload r)
                                   :state (if (request-dependencies r) :blocked (request-state r))
                                   :cost (request-cost r) :parent (request-parent r)
                                   :dependencies (request-dependencies r)
                                   :priority (request-priority r) :retries (request-retries r)))))
         (credit-sink-put-control outbox (message-string (list 'rmr-tasks rows)))))
      (:stats-wire
       (credit-sink-put-control outbox
                                (message-string (list 'stats (snapshot-stats kernel state)))))
      (:stats-sync
       (mbox-send (second event) (snapshot-stats kernel state)))
      (:clear-caches
       (mapc #'funcall *cache-clearers*))
      (:ping
       (credit-sink-put-control outbox (message-string (list* 'pong (second event)))))
      (:shutdown
       (initiate-shutdown kernel state outbox (second event))))))

(defun schedule-requests (kernel total-workers reactor-live reactor-limit)
  "Sequential coordinator process `P_scheduler'."
  (let ((state (make-scheduler-state total-workers reactor-live reactor-limit))
        (control (kernel-control kernel)))
    (loop
      (when (and (scheduler-state-closing state)
                 (zerop (hash-table-count (scheduler-state-requests state)))
                 (<= (scheduler-state-live-workers state) 0)
                 (not (scheduler-state-reactor-live state)))
        (dolist (event (mbox-drain control))
          (scheduler-step kernel state event))
        (setf (kernel-final-stats kernel) (snapshot-stats kernel state))
        (when (scheduler-state-shutdown-gate state)
          (sb-concurrency:open-gate (scheduler-state-shutdown-gate state)))
        (return))
      (let ((now (get-internal-real-time)) (next nil))
        (loop for request = (first (scheduler-state-timed state))
              for left = (and request (- (request-deadline request) now))
              while request
              do (when (plusp left) (setf next left) (return))
                 (pop (scheduler-state-timed state))
                 (setf (request-expired request) t)
                 (cancel-in-state state (kernel-outbox kernel) request))
        (when *iv-retry*
          (let ((retry (ceiling internal-time-units-per-second 100)))
            (setf next (if next (min next retry) retry))))
        (let ((event (mbox-recv control :timeout
                                (and next (/ next internal-time-units-per-second)))))
          (when (and *iv-retry* (null event))
            (setf *iv-retry* nil)
            (dolist (class '(:cpu :io :reactor)) (dispatch-class kernel state class)))
          (when event
            (scheduler-step kernel state event)
            ;; A completion can make work runnable in another pool.
            (when (member (first event) '(:settled :reactor-settled :worker-lost))
              (dolist (class '(:cpu :io :reactor)) (dispatch-class kernel state class)))))))))

(defun scheduler-loop (kernel total-workers reactor-live reactor-limit)
  (let* ((*audit-epoch* (kernel-epoch kernel))
         (*iv-pool* (sb-ext:posix-getenv "LISPM_IV_POOL"))
         (*iv-role* (sb-ext:posix-getenv "LISPM_IV_ROLE"))
         (*iv-retry* nil)
         (*iv-held* (and *iv-pool* (make-hash-table)))
         (*app-budget* (rmr-setting "LISPM_APP_CREDITS" 32 256))
         (*heap-watermark* (* 1048576 (rmr-setting "LISPM_HEAP_MB" 512 65536)))
         (*loss-limit* (rmr-setting "LISPM_WORKER_RESTARTS" 3 32))
         (path (sb-ext:posix-getenv "LISPM_RMR_AUDIT"))
         (*rmr-audit* (and path (plusp (length path)) (sb-concurrency:make-mailbox)))
         (*rmr-audit-thread*
           (when *rmr-audit*
             (handler-case
                 (sb-thread:make-thread #'audit-writer :name "RMR audit"
                                        :arguments (list *rmr-audit* (sb-ext:parse-native-namestring path)))
               (error (err) (format *error-output* "RMR audit unavailable: ~A~%" err) nil)))))
    (unwind-protect (schedule-requests kernel total-workers reactor-live reactor-limit)
      (when *rmr-audit-thread*
        (sb-concurrency:send-message *rmr-audit* :stop)
        (sb-thread:join-thread *rmr-audit-thread* :timeout 1 :default nil)))))

;;;; Worker and Writer processes

(defun run-request (kernel request)
  "Execute REQUEST's job function and return (STATUS VALUE)."
  (let* ((*kernel* kernel)
         (*request* request)
         (outcome (catch 'cancelled
                    (handler-case
                        (list 'success (funcall (job-function (request-job request))
                                                (request-input request)))
                      (serious-condition (condition)
                        (list 'failed (condition-text condition)))))))
    (or outcome (list 'cancelled nil))))

(defun worker-loop (kernel class)
  "Sequential worker process `P_worker': announces readiness, receives one
request on its private mailbox, executes it, and posts `:settled'."
  (let ((control (kernel-control kernel))
        (inbox (make-mbox :name (format nil "~(~A~)-worker" class))))
    (let ((clean nil))
      (unwind-protect
           (loop
             (mbox-send control (list :worker-ready class inbox))
             (let ((message (mbox-recv inbox)))
               (when (eq message :stop)
                 (setf clean t)
                 (return))
               (let ((outcome (run-request kernel message)))
                 (loop repeat (request-retries message)
                       while (and (eq (first outcome) 'failed) (not (request-cancelled message)))
                       do (setf outcome (run-request kernel message)))
                 (mbox-send control (list :settled message (first outcome) (second outcome) inbox)))))
        (unless clean
          (mbox-send control (list :worker-lost class inbox sb-thread:*current-thread*)))))))

(defun write-loop (outbox sink)
  "Sequential writer process `P_writer': drains OUTBOX into SINK until closed."
  (loop for messages = (credit-sink-take outbox)
        while messages
        do (funcall sink messages)))

(defun start-kernel (sink &key (cpu-workers 2) (io-workers 4) (subworkers 3) reactor-slots)
  "Start a CSP kernel process network and return its handle.
CPU-WORKERS, IO-WORKERS, SUBWORKERS and REACTOR-SLOTS bound the concurrency pools."
  (let* ((control (make-mbox :name "lispm-kernel control"))
         (outbox (make-credit-sink :limit *outbox-limit*))
         (wg (make-work-group :workers subworkers :name "lispm-kernel subworker"))
         (total (+ cpu-workers io-workers))
         (kernel (make-kernel control outbox wg)))
    (setf (gethash :cpu (kernel-pool-sizes kernel)) cpu-workers
          (gethash :io (kernel-pool-sizes kernel)) io-workers)
    (when *reactor-starter*
      (setf (kernel-reactor kernel) (funcall *reactor-starter* kernel)))
    (setf (kernel-writer kernel)
          (sb-thread:make-thread #'write-loop
                                 :name "lispm-kernel writer"
                                 :arguments (list outbox sink))
          (kernel-scheduler kernel)
          (sb-thread:make-thread #'scheduler-loop
                                 :name "lispm-kernel scheduler"
                                 :arguments (list kernel total
                                                  (and (kernel-reactor kernel) t)
                                                  reactor-slots)))
    (flet ((spawn-pool (class count)
             (loop for index from 1 to count
                   collect (sb-thread:make-thread
                            #'worker-loop
                            :name (format nil "lispm-kernel ~(~A~) worker ~D" class index)
                            :arguments (list kernel class)))))
      (setf (kernel-workers kernel)
            (append (spawn-pool :cpu cpu-workers) (spawn-pool :io io-workers))))
    (when *agent-manager-starter*
      (setf (kernel-agents kernel) (funcall *agent-manager-starter* kernel)))
    kernel))

(defun close-control-channel (kernel)
  "Seal KERNEL against new `post-control' callers and wait for in-flight sends."
  (loop
    (let ((old (kernel-control-state kernel)))
      (when (not (logbitp 0 old))
        (return))
      (when (eql old (sb-ext:compare-and-swap (kernel-control-state kernel)
                                              old (logand old (lognot 1))))
        (return))))
  (loop until (zerop (ash (kernel-control-state kernel) -1))
        do (sb-thread:thread-yield)))

(defun stop-kernel (kernel &key (timeout 10))
  "Close KERNEL cleanly: cancel active work, join agents, scheduler,
reactor, workers, subworkers and writer within TIMEOUT seconds."
  (when (cancel! (kernel-closed kernel))
    (let ((agents (kernel-agents kernel)))
      (when agents
        (handler-case (funcall (agent-manager-handle-stop-fn agents))
          (serious-condition () nil))
        (when (agent-manager-handle-thread agents)
          (sb-thread:join-thread (agent-manager-handle-thread agents)
                                 :default nil :timeout timeout))))
    (close-control-channel kernel)
    (let ((gate (sb-concurrency:make-gate :name "kernel-shutdown" :open nil)))
      (mbox-send (kernel-control kernel) (list :shutdown gate))
      (sb-concurrency:wait-on-gate gate :timeout timeout)
      (dolist (worker (kernel-workers kernel))
        (sb-thread:join-thread worker :default nil :timeout timeout))
      (let ((reactor (kernel-reactor kernel)))
        (when (and reactor (reactor-handle-thread reactor))
          (sb-thread:join-thread (reactor-handle-thread reactor) :default nil :timeout timeout)))
      (sb-thread:join-thread (kernel-scheduler kernel) :default nil :timeout timeout)
      (stop-work-group (kernel-subworkers kernel) :timeout timeout)
      (credit-sink-close (kernel-outbox kernel))
      (sb-thread:join-thread (kernel-writer kernel) :default nil :timeout timeout)))
  kernel)

(defun kernel-stats (kernel)
  "Ask KERNEL's coordinator for a consistent stats plist."
  (if (cancelled-p (kernel-closed kernel))
      (kernel-final-stats kernel)
      (let ((reply (make-mbox :name "stats-reply")))
        (mbox-send (kernel-control kernel) (list :stats-sync reply))
        (or (mbox-recv reply :timeout 5) (kernel-final-stats kernel)))))

;;;; Parallel work within a request (persistent work-group + caller work-helping)

(defvar *standalone-subworkers* nil
  "Lazy persistent work-group used only when `parallel-map' is called outside a kernel.")

(defun stop-standalone-subworkers ()
  "Stop any standalone work-group before saving an SBCL core image."
  (let ((wg *standalone-subworkers*))
    (when wg
      (setf *standalone-subworkers* nil)
      (stop-work-group wg :timeout 2))))

(defun stop-background-helpers ()
  "Stop all lazy process-wide background helper pools (`*standalone-subworkers*', `P_cache')."
  (mapc #'funcall *background-stoppers*)
  nil)

(pushnew 'stop-standalone-subworkers *background-stoppers*)
(pushnew 'stop-background-helpers sb-ext:*save-hooks*)

(defun current-work-group ()
  (if *kernel*
      (kernel-subworkers *kernel*)
      (or *standalone-subworkers*
          (let ((fresh (make-work-group :workers 3 :name "lispm-kernel standalone-subworker")))
            (if (eq nil (sb-ext:compare-and-swap *standalone-subworkers* nil fresh))
                fresh
                (progn
                  (stop-work-group fresh :timeout 1)
                  *standalone-subworkers*))))))

(defun parallel-map (function list &key (threads 4))
  "Return (mapcar FUNCTION LIST) across persistent CSP subworkers plus the
calling thread (work-helping), without spawning per-request OS threads."
  (let* ((kernel *kernel*)
         (request *request*)
         (token (and request (request-token request)))
         (wg (current-work-group)))
    (checkpoint)
    (let ((results (work-group-map
                    wg function list
                    :threads threads
                    :token token
                    :context (lambda (thunk)
                               (let ((*kernel* kernel)
                                     (*request* request))
                                 (catch 'cancelled
                                   (funcall thunk)))))))
      (checkpoint)
      results)))

;;;; Emitting chunks

(defun emit (datum)
  "Send DATUM to Emacs (or the request's internal `chunk-sink') as a chunk.
Applies byte-credit backpressure against `*outbox-limit*' when writing to
Emacs and wakes immediately if the request's cancellation token fires."
  (let ((request *request*))
    (checkpoint)
    (when request
      (let ((sink (request-chunk-sink request)))
        (if sink
            (funcall sink datum)
            (credit-sink-put-chunk (kernel-outbox *kernel*)
                                   (message-string (list 'chunk (request-id request) datum))
                                   :token (request-token request)
                                   :limit *outbox-limit*)))
      (checkpoint))
    datum))

;;;; Messages from Emacs (P_reader -> P_scheduler / P_agents channels)

(defun post-control (kernel event)
  "Send EVENT to KERNEL's coordinator, or handle closed-kernel rejection.
Uses lock-free sender pinning so every accepted EVENT arrives before `:shutdown'."
  (loop
    (let ((old (kernel-control-state kernel)))
      (unless (logbitp 0 old)
        (case (first event)
          (:submit
           (credit-sink-put-control
            (kernel-outbox kernel)
            (message-string (list 'done (second event) 'rejected 'closed))))
          (:submit-internal
           (let ((done-sink (eighth event)))
             (when done-sink
               (handler-case (funcall done-sink 'rejected 'closed)
                 (serious-condition () nil))))))
        (return nil))
      (when (eql old (sb-ext:compare-and-swap (kernel-control-state kernel) old (+ old 2)))
        (unwind-protect
             (mbox-send (kernel-control kernel) event)
          (sb-ext:atomic-decf (kernel-control-state kernel) 2))
        (return t)))))

(defun send-agent-command (kernel command)
  "Forward COMMAND to KERNEL's `P_agents' coordinator if active and open."
  (let ((agents (kernel-agents kernel)))
    (when (and agents (logbitp 0 (kernel-control-state kernel)))
      (funcall (agent-manager-handle-send-fn agents) command)
      t)))

(defun handle-message (kernel message)
  "Validate MESSAGE from Emacs and forward it to `P_scheduler' or `P_agents'.
Return :quit when Emacs asks the kernel to end."
  (unless (and (consp message) (keywordp (first message)))
    (message-error "A message is a list headed by a symbol, not ~S" message))
  (destructuring-bind (head &rest arguments) message
    (ecase head
      (:submit
       (destructuring-bind (id name input &key (owner 0) (generation 0) (priority 0)
                                    parent dependencies ttl (cost 1) (retries 0)
                                    application workload) arguments
         (unless (or (and (null application) (null workload))
                     (and (stringp application) (<= 1 (length application) 128)
                          (every (lambda (c) (or (alphanumericp c) (find c ".-_"))) application)
                          (member workload '(:interactive :foreground :compute :io :agent :index :maintenance))))
           (message-error "Invalid application context"))
         (check-type parent (or null (integer 0)))
         (check-type ttl (or null (integer 1 86400000)))
         (check-type cost (integer 1 256))
         (check-type retries (integer 0 2))
         (unless (and (listp dependencies) (<= (length dependencies) 64)
                      (every (lambda (n) (typep n '(integer 0))) dependencies))
           (message-error "Invalid dependencies"))
         (check-type id (integer 0))
         (check-type name keyword)
         (check-type owner integer)
         (check-type generation integer)
         (check-type priority (integer -100 100))
         (post-control kernel (list :submit id name input owner generation priority
                                    parent dependencies ttl cost retries application workload))))
      (:cancel
       (destructuring-bind (id) arguments
         (check-type id (integer 0))
         (post-control kernel (list :cancel id))))
      (:supersede
       (destructuring-bind (owner generation) arguments
         (check-type owner integer)
         (check-type generation integer)
         (post-control kernel (list :supersede owner generation))))
      (:rmr-tasks
       (post-control kernel '(:rmr-tasks)))
      (:stats
       (post-control kernel '(:stats-wire)))
      (:clear-caches
       (post-control kernel '(:clear-caches)))
      (:ping
       (post-control kernel (list :ping arguments)))
      (:agent-start
       (destructuring-bind (session config) arguments
         (check-type session string)
         (check-type config list)
         (send-agent-command kernel (list :agent-start session config))))
      (:agent-turn
       (destructuring-bind (session input) arguments
         (check-type session string)
         (check-type input list)
         (send-agent-command kernel (list :agent-turn session input))))
      (:agent-cancel
       (destructuring-bind (session) arguments
         (check-type session string)
         (send-agent-command kernel (list :agent-cancel session))))
      (:agent-effect-reply
       (destructuring-bind (session effect-id status result) arguments
         (check-type session string)
         (check-type effect-id integer)
         (check-type status keyword)
         (send-agent-command kernel (list :agent-effect-reply session effect-id status result))))
      (:agent-approval-decision
       (destructuring-bind (session call-id decision &key reason) arguments
         (check-type session string)
         (check-type call-id string)
         (check-type decision keyword)
         (send-agent-command kernel (list :agent-approval-decision session call-id decision reason))))
      (:agent-viewport-subscribe
       (destructuring-bind (session mode) arguments
         (check-type session string)
         (check-type mode keyword)
         (send-agent-command kernel (list :agent-viewport-subscribe session mode))))
      (:agent-resync
       (destructuring-bind (session &key since-seq) arguments
         (check-type session string)
         (check-type since-seq (or null integer))
         (send-agent-command kernel (list :agent-resync session since-seq))))
      (:agent-list
       (when arguments
         (message-error "(agent-list) takes no arguments"))
       (send-agent-command kernel '(:agent-list)))
      (:agent-stop
       (destructuring-bind (session) arguments
         (check-type session string)
         (send-agent-command kernel (list :agent-stop session))))
      (:quit :quit))))

(defun submit-id (line)
  "Return the request ID of LINE when it starts as (submit ID, else nil."
  (let ((prefix "(submit "))
    (when (and (> (length line) (length prefix))
               (string= prefix line :end2 (length prefix)))
      (let ((end (position-if-not #'digit-char-p line :start (length prefix))))
        (when (and end (> end (length prefix))
                   (member (char line end) '(#\Space #\Tab #\( #\" #\[)))
          (parse-integer line :start (length prefix) :end end))))))

(defun handle-line (kernel line)
  "Parse LINE from Emacs and send the resulting command or `:malformed' event
to `P_scheduler'.  Return :quit when Emacs asks the kernel to end."
  (handler-case (handle-message kernel (read-message line))
    (error (condition)
      (post-control kernel (list :malformed (submit-id line) (condition-text condition)))
      nil)))
