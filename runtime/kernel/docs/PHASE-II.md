# LispM Native RMR II • Apple Silicon engineering preview

Based on LispMachineLab/lispm 0.29.2 at 0c11a3a5ce3f2e6dd565304c4606b0e41c8c5614. Phase I revision f208142233efa5d2bfd4077af39ecb84b4243af7 remains on feature/kernel-rmr. All changes on feature/native-rmr-ii are under runtime/kernel. Original AGPL notices and desktop are retained. Earlier RMR documents describe the historical preview. See [results](phase2/BENCHMARKS.md) and [validation](phase2/VALIDATION.md).

## Install and trial

From the extracted LispM-RMR root on macOS arm64, use a new destination. This optional installer verifies the manifest and copies the distribution, including the local SBCL image. It never replaces the user's existing LispM installation. The image is a development build without Developer ID notarization. If blocked, build from reviewed sources. A GUI Emacs 30.1+ with SVG, normal LispM packages, authentication service and network access may be needed on first use. Native builds use SBCL 2.6.11 and Make. The compiler integration test uses cc.

~~~sh
shasum -a 256 -c runtime/kernel/docs/phase2/SHA256SUMS
sh runtime/kernel/scripts/install-phase2.sh
cd "$HOME/Applications/LispM-RMR-II"
/Applications/Emacs.app/Contents/MacOS/Emacs --init-directory "$PWD/desktop"
~~~

The script also accepts an absolute path. For an isolated trial use a separate account or temporary HOME. Use the graphical Emacs executable available on your system. No standalone Mac app bundle is included. Existing preferences remain respected. To roll back, exit the preview and return to your previous installation. Keep your data. Do not switch versions inside a running session.

~~~sh
make -B -C runtime/kernel all
make -C runtime/kernel compile test-native-rmr
make -C runtime/kernel test-lisp
make -C runtime/kernel test-emacs LISPM_UI=../../sdk LISPM_AGENT=../../agent/lisp LISPM_AUTH=../auth
~~~

The upstream installer and build tools remain available. Installing from upstream separately may fetch the official release. Check (locate-library "lispm-kernel") and (lispm-kernel-feature-p (lispm-kernel-desktop-runtime) :rmr-v2) after startup. A local build is the default. Explicit download preferences are respected but upstream pins cannot authenticate these changed sources. Set lispm-kernel-program-source to 'build for Phase II. Use git am with docs/phase2/kernel-rmr.mbox on a separate branch at the original commit. REVISION identifies the source commit. Generated binary, release metadata and SBCL notices are archive additions.

## Native scheduler and API

The SBCL reader posts validated messages to P_scheduler. Each request has an owner, generation, job, ID, priority, relative deadline, parent, unresolved edges, pool, cost, cancellation token and retry limit. Internal agent submissions keep negative IDs. Ordinary desktop work uses the existing connection. Phase I named services keep their own process and Elisp queue for compatibility. Submit each action through one interface.

Defaults are two CPU workers, four I/O workers, three subworkers and 128 reactor slots. Tune with the original command-line options. Admission reserves 256 total weighted credits with 64 requests per owner. This is a concurrency limit. OS scheduling and physical memory are unchanged. Blocked tasks consume credits without occupying a worker. Immutable edges point to smaller IDs under the same owner and generation, excluding cycles. Late links consult 512 recent outcomes. Native parent is a required predecessor. Failure, cancellation and timeout block descendants. Phase I parent remains a cancellation group. Owners are trusted connection labels. Superseding generations suppresses stale callbacks.

~~~elisp
(let* ((rt (lispm-kernel-desktop-runtime))
       (id (lispm-kernel-submit rt 'echo 1 :owner 101 :priority 5 :timeout 3)))
  (lispm-kernel-submit rt 'echo 2 :owner 101 :dependencies (list id)
                       :cost 2 :timeout 3 :retries 1
                       :on-result (lambda (kind result) (message "%S %S" kind result))))
~~~

Wait for :rmr-v2 in hello before using extensions. Protocol 1 keeps (submit ID JOB INPUT :owner O :generation G :priority P). Optional keys are :parent ID, :dependencies (ID ...), :cost 1..256, :ttl 1..86400000 milliseconds and :retries 0..2. Elisp derives TTL from positive :timeout seconds up to one day after negotiation. Longer timeouts stay client-side. Legacy peers receive the original frame. Explicit unsupported policies signal before sending. Cancel through lispm-kernel-cancel. Results arrive through the original frame clock or dispatch timer. A sorted deadline list controls mailbox sleep. A request due within 100 ms gains ten priority points. Aging adds one every 50 ms. Running jobs need cooperative checkpoints. A deadline starts at admission. Native expiration counts in both :timeouts and legacy :cancelled.

lispm-kernel-stats includes :credits, :blocked, :dispatches, cumulative :queue-us, :max-queue-us, :active-workers, :worker-losses, :worker-restarts, :audit-dropped and :cpu-us. Queue time includes dependency waits. A worker unwind reports the assigned mailbox. The scheduler fails that work without replay and allows three replacements per kernel lifetime. Depleted pools can require deadlines or operator restart. Emacs desktop restarts a lost kernel on demand with existing backoff. Named services add handshake timeout and a circuit breaker. No independent production watchdog for frozen Emacs.

Only echo and read-file-range permit bounded immediate retries on reported job errors. A repeated read may see new contents. No automatic replay after disconnect. Treat in-flight external actions as uncertain and reconcile before resubmission. Nonzero process exits retain the legacy callback format and fail graph dependencies. No exactly-once guarantee.

Set LISPM_RMR_AUDIT to a private local file per kernel before launch. Use protected directories and rotate between sessions. A separate thread appends version, universal time, PID, ID, owner, generation, job, parent, cost and transition. The mailbox admits 1024 records. Slow or unavailable logging can drop records. Check stderr and stats. There is no fsync guarantee. Phase I lispm-rmr-checkpoint and lispm-rmr-restore persist only quiescent service counters. Active graphs, worker stacks and external effects are never replayed.

## Compatibility boundaries

Session scans, package downloads, exec, file searches and agent jobs already using SBCL enter the scheduler automatically. Synchronous traversal inside applications, package-vc, process-send-string under pressure, callbacks, decoding, GC, input and redisplay can still stall Emacs. No Emacs C patch, toolkit change or mandatory application bundle. Receive buffering is limited to 32 MiB or 65536 complete lines per connection. Overflow closes the connection with lost work. Outgoing writes and every internal mailbox are not covered. A future client can use hello, submit, cancel, supersede and stats directly. Editor effects and App Kit continue to rely on Emacs.
