# Native RMR III · interfaces and recovery

The original App Kit, desktop launcher and frame clock remain in Emacs. The window setup hook schedules discovery through a short-lived isolated Python interpreter. Only registration and visible actions run in Emacs. The Apps manager adds one button. Finder recognizes local bundle directories outside the file chooser. The client limits concurrent metadata operations to eight, output to 2 MiB and duration to 60 s. Notifications coalesce over 250 ms. The registry on disk is disposable. Legacy applications need no changes.

## Application API

During a trusted Elisp entry, lispm-lapp-id, lispm-lapp-arguments and lispm-lapp-support give launch context. Attach one main buffer with lispm-lapp-attach. Its kill hook cancels owned work. Use `(lispm-lapp-open ID ARGS)` for an interactive authorized launch and `(lispm-lapp-close ID)` for cleanup. An independent app receives argv, LISPM_APPLICATION_ID, LISPM_APPLICATION_SUPPORT, LISPM_BUNDLE and LISPM_RECEIPT. Run from its support directory. A supervised application and its services share one kernel exec task. Each child is tracked by the supervisor, without a separate native task per service. Service state and credentials are never supplied by the registry.

~~~elisp
(lispm-lapp-submit lispm-lapp-id 'echo "ready"
                   (lambda (status value) (message "%S %S" status value))
                   :timeout 5 :priority 10)
(lispm-kernel-tasks (lispm-kernel-desktop-runtime) (lambda (rows) (message "%S" rows)))
~~~

The submit wrapper returns a native request ID and accepts :dependencies and :parent. Callback chunk events precede terminal results. Closing an instance removes its callbacks and requests cooperative cancellation. Independent applications are single-instance under a file lock. Output is shown as bounded individual messages. Native main exit, failed supervision, disconnect and nonzero exit are reported. In-process apps must cooperate on teardown. No forced unload of Lisp symbols.

## Scheduling

Protocol 1 adds :rmr-v3 and keeps :rmr-v2. Submit :application "org.example.app" and :workload :foreground together after negotiation. An application ID groups instance owners. Existing negative actor IDs and callers without a context retain their original path. Parent and dependency links must use the same application, owner and generation. The read-only (rmr-tasks) request returns IDs, owner, generation, job, application, workload, state, credits, priority, parent, unresolved links and retries. Inputs and results are excluded.

The scheduler allocates slots dynamically from fixed CPU/I/O/reactor pools. It skips ineligible work, then selects by existing age, deadline and priority. Interactive adds 20, foreground adds 10, index and maintenance subtract 10. Application-tagged requests admit up to LISPM_APP_CREDITS (32 default, range 1–256) shared across owners. Up to eight run per owner. A candidate may start when its application's total running count is below the class threshold. Interactive 8, foreground 6, io 4, compute and agent 2, index and maintenance 1. Above 75% global credits or LISPM_HEAP_MB (512 default, SBCL dynamic usage), lower classes contract to one at the next scheduling decision. No forced eviction. This measures kernel heap rather than system RAM pressure. Stats add :applications, :application-budget, :pressure, :restart-limit and :offline-pools.

LISPM_WORKER_RESTARTS (1–32, default 3) limits replacement attempts per rolling minute. A depleted pool fails queued work and rejects new jobs. Other classes remain operational. Restart the kernel to restore a fully offline pool. Credits are advisory scheduling costs. The optional CPU limit and lower nice priority on independent indexing/maintenance use POSIX facilities. There is no kernel-wide enforcement of per-app memory, XNU QoS or disk bandwidth.

## Supervision and recovery

The standard desktop uses Phase II stdio and Emacs demand recovery. For independent kernel supervision start the following in a separate terminal and leave it running. Use a short private directory owned by the current user. Only one desktop client should attach at a time.

~~~sh
python3 -I runtime/launch/supervisor.py runtime/kernel/build/lispm-kernel "$HOME/.lispm/phase3-run"
~~~

In another terminal, from the same installation, use `LISPM_RMR_SOCKET="$HOME/.lispm/phase3-run/kernel.sock" sh "Start LispM.command"`. The normal desktop backoff reconnects on demand using a fresh request ID range. Never use this setting for Phase II. Stop the independent supervisor with Ctrl-C. Socket binding must be permitted. The supervisor responds to process exit signals independently of Emacs. Its own failure needs a manual relaunch. It does not detect an alive but wedged SBCL main thread. Services can opt in to heartbeats. Restartable processes get bounded exponential backoff starting at 250 ms with three retries per minute by default. Main app actions never auto-replay. Exiting the main process terminates managed service groups. A child that detaches into a different session may escape cleanup.

Instance checkpoints are atomic JSON snapshots with digest, dependencies, receipt and child states. Status classifies abandoned active records as ambiguous when no supervisor lock remains. App events rotate at 1 MiB with one backup. LISPM_RMR_AUDIT enables a separate native writer per kernel. Set a distinct private path per process. Its 1024-entry queue counts :audit-dropped. LISPM_AUDIT_KB defaults to 4096 with one backup. LISPM_AUDIT_MODE=sync requests fsync in the writer. The scheduler does not wait for persistence. Inspect a stopped kernel via `python3 runtime/launch/recover.py /absolute/path/to/audit`. The tool reconstructs recorded outstanding edges and terminal outcomes using PID, epoch and ID. Missing terminal records for read-like jobs become interrupted. Other unfinished jobs are ambiguous. Dropped or rotated data limits reconstruction. It never evaluates or resubmits work. Phase II service counter restore is still available. No automatic graph replay, transaction across external effects, or exactly-once claim.

Independent execution can continue while Emacs is busy. GUI input, drawing, trusted Elisp, buffer handling, consent, IPC callbacks and some package setup still depend on the Emacs loop. Moving presentation later requires an independent event client and explicit state synchronization. No GNU Emacs C changes.
