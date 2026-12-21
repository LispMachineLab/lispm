# Managed service API v1

The API is local trusted Emacs Lisp. Use lexical binding for asynchronous callbacks. Existing lispm-kernel-submit callers can keep their current code. Example with a trusted existing program, using the path exported in LISPM_KERNEL_PROGRAM:

```elisp
(require 'lispm-kernel-rmr)
(lispm-rmr-register 'build
                    (list (getenv "LISPM_KERNEL_PROGRAM")
                          "--cpu-workers" "2" "--io-workers" "4")
                    :version 1 :limit 4 :owner-limit 2 :budget 8)
(lispm-rmr-probe 'build (lambda (kind value) (message "%S %S" kind value)))
(lispm-rmr-status 'build)
```

An example for a reviewed C project containing main.c:

```elisp
(let* ((dir (expand-file-name "~/demo/"))
       (report (lambda (kind value) (message "%S %S" kind value)))
       (scan (lispm-rmr-search 'build dir "main" report :owner 7))
       (compile-id (lispm-rmr-exec 'build (executable-find "cc")
                                   '("main.c" "-o" "hello") dir report
                                   :owner 7 :dependencies (list scan) :cost 2)))
  (lispm-rmr-exec 'build (expand-file-name "hello" dir) nil dir report
                  :owner 7 :dependencies (list compile-id)))
```

|Operation|Contract|
|---|---|
|lispm-rmr-register NAME PROGRAM|Symbol and executable or argv list. Maximum 32 service names. Optional :version 1, :capacity 64 (1–256), :limit 8 (1–64), :owner-limit and :io-limit default to limit, :budget 64, :retries 3 (0–12), :delay 0.25 seconds. :log is a dedicated trusted local path. Replace only a stopped service.|
|lispm-rmr-submit NAME JOB INPUT|Return a session-unique ID. Input uses upstream data types, bounded to an estimated 1 MiB and fixnum integers. Optional :owner 0–2147483647, :context string up to 128 characters, :priority -100…100, :timeout seconds (default 60), :cost positive units, :parent active ID, :dependencies up to 64 IDs, :on-result function.|
|lispm-rmr-cancel NAME ID OWNER|Default owner zero. Cancel active descendants and root. An already finished process can win the cancellation race.|
|lispm-rmr-status NAME|Version, state, ready worker counts, active records, latest 64 finished records, 64 events, restart counters and last error. Request IDs belong to the current native process. Task IDs belong to the Emacs session.|
|lispm-rmr-probe NAME CALLBACK|High-priority echo with two-second timeout including queue delay. Does not automatically restart a slow service.|
|lispm-rmr-search NAME ROOT PATTERN CALLBACK|Async kernel search. Use a local absolute directory. :max-matches defaults to 200, max file size 1 MiB.|
|lispm-rmr-exec NAME PROGRAM ARGS DIRECTORY CALLBACK|Absolute local program and directory, list of arguments. No shell interpolation. Service environment inherited. Streams combined output. Exit other than zero or a signal means failed for managed dependencies.|
|lispm-rmr-shutdown NAME CANCEL|Drain by default. Optional non-nil CANCEL requests cancellation. Observe stopped before replacing.|
|lispm-rmr-reset NAME|Reset an empty stopped/open service to idle. Next submission starts it.|
|lispm-rmr-checkpoint NAME PATH, lispm-rmr-restore NAME PATH|Local JSON counters for an empty service. Restore only into a fresh matching registration. No commands, credentials, pending effects, callbacks or runtime image restored.|

Callbacks take KIND VALUE. Intermediate chunk events can repeat. Terminal kinds are success, failed, cancelled, rejected, timeout, lost and dependency-failed. Invalid admission signals lispm-rmr-error before queueing. History uses timestamps in seconds and queue/elapsed durations in ms. Dependencies may target active tasks or retained history of the same owner and service. Old IDs outside history are refused. Output consumers must keep callbacks short. The host clock and Emacs event loop limit precision.
