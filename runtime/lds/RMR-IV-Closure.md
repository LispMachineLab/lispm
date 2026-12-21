# RMR IV Complete · provisional release candidate

16 December 2026. Release review remains open. See RMR-IV-Validation.md for gate decisions. This document supersedes the status in RMR-IV-Release.md and RMR-IV-Tests.md, which describe the previous checkpoint. Source ancestry is work/lds-independent, b7cf016 → eeb15217fecb0f7813397019bf4edf863f4922bf (iv-complete-base) → rmr-iv-complete-provisional. Input LispM-RMR-IV-Final-source.zip SHA-256 1dd2c3e40a00e64f48f8e6b0926d611b09bcd42011f2ae09214b3887d4282d2d.

## Installation and recovery

Use Apple Silicon, Python 3.9+, SBCL, graphical Emacs with SVG and the existing LispM dependency cache described in PHASE-IV.md. Use the arm64 ZIP. From the extracted LispM-IV directory run

~~~sh
shasum -a 256 -c runtime/launch/release/SHA256SUMS
sh install-phase4.sh "$HOME/Applications/LispM-IV-Complete"
cd "$HOME/Applications/LispM-IV-Complete"
sh "Start LispM.command"
~~~

Keep the previous installation. Back up ~/.lispm before first launch. Quit through Emacs and wait for the launcher to exit before changing versions. Never run both against one profile. For the supervised path launch from the installed root with

~~~sh
LISPM_LDS=retained sh "Start LispM.command"
~~~

The default remains the original desktop. If initialization fails, use the original launcher without LISPM_LDS. After repeated host failures quit and relaunch. Do not unlink a live socket. Session snapshots are transient and cannot recover unsaved buffers. Roll back by quitting, running sh runtime/lds/uninstall.sh from the new install and launching the previous directory. This verifies then moves the installation into a sibling quarantine directory. Preserve locally modified files separately if verification fails. Restore a profile backup separately only when necessary.

## Process and interface baseline

launch.py owns the retained session, private directory, role slots, host, primary and viewer. host.py brings up Unified IPC, kernel and display/desktop services before the launcher releases the clients. An atomic current pointer identifies a fresh hostN.sock. Host recovery uses a new generation and registration, not an assumption that an old request finished. Heartbeat and parent checks supplement process exit. Restart limits are four host starts and three abnormal viewer restarts per minute. The editor retains ownership of its own lifecycle.

| Owner | Independent work | Boundary |
|---|---|---|
| SBCL RMR | Worker dispatch, dependencies, cancellation, deadlines and recovery | Per-kernel queues and worker budgets. Cooperative Elisp remains on Emacs |
| Desktop service | Navigation and retained desktop state | Emacs publishes authoritative desktop content |
| LDS and viewer | Retained SVG, surface selection, focus, visibility, resize, local input and redraw | C-c n cycles projected surfaces. Eight desktop/Finder projections. No arbitrary live buffer replication |
| Viewer Finder adapter | C-c f, Home, original Lisp Finder navigation, selection and 64-entry history | Separate Elisp runtime. Complex Finder actions, custom wallpaper and large listings beyond 128 items need parity review |
| Viewer status | M-x lds-session-status queries app.list and admission | Service must be reachable |
| Primary | Editing, modes, original AppKit, menu commands, other apps including Stickies, file choosers | Primary-only actions unavailable during pause. No general application extraction or independent SDK |

Existing v1 framing and methods remain authoritative in runtime/ipc/protocol.py and broker.py. Negotiate hello once per connection. Correlate by connection and ID. Reject pending duplicates and the last 512 completed IDs. This is bounded deduplication, not durable exactly-once execution. Respect advertised line, pending, forwarding and output limits. A two-second client drain bound limits stalled writes. Cancellation can race completion. Treat a disconnected mutation as outcome unknown, inspect fresh state and never automatically replay it. Session epochs, integer sequence checks and surface bindings reject outdated input. Dropped connections discard pending viewer input. Changed snapshots are atomically saved about every 400 ms in display.json and desktop.json. finder.json stores paths and history. A crash may lose recent state. No command queue is restored.

## Concurrency, ownership and trust audit

The existing kernel protocol is unchanged. LISPM_IV_POOL and role select private Darwin flock leases before worker dispatch. Slot 0 protects broker work, 1–2 protect primary work, 3–7 are shared. Nonblocking acquisition avoids sleeping on a peer's lock under scheduler ownership. Saturation requeues work, with idle retry around 10 ms. Timeout and cancel must still run. Settlement, loss and unwind release descriptors. Process exit releases OS locks. admission samples are observational and may race dispatch. Never replace slot files mid-session. Standalone kernels and missing pools can operate locally. This bounds participating concurrent dispatch, not global CPU, memory, per-user fairness or all descendants.

The broker refuses forwarding cycles before dispatch. This can conservatively refuse overlapping service calls. Deadlines bound waits but cannot reverse application side effects. A stuck external subprocess or synchronous editor handler remains a risk. No proof of deadlock freedom or leak freedom. Check host PID turnover and drain slots during recovery.

Private directories, restrictive socket permissions and active-listener checks are the local trust boundary. Use a fresh owned path and preserve ambiguous existing sockets. Real listener behavior still requires native validation. Same-user processes, trusted Lisp code and launch environment remain trusted. No remote authentication, sandbox or protection against a malicious same-user peer. Paths and SVG can contain sensitive information.

## Provenance and Toolkit review

Root, builtin/stickies, desktop, runtime/auth, runtime/gl, runtime/kernel, runtime/security and sdk LICENSE files carry GNU AGPL v3 texts. Preserve notices and individual file terms including AGPL-3.0-or-later headers. Ship matching source, patches, build instructions and applicable network source offer. The ARM archive includes SBCL COPYING and CREDITS under runtime/launch/release, revision and patches. Emacs and cached dependencies are external. No licensing change. Review embedded Lisp dependencies, asset provenance, corresponding source completeness and signing before public redistribution. No clearance claimed.

For Toolkit review use the tagged bundle, raw results and protocol limits. First repeat the blocked native tests, inspect visual parity and stale actions after reconnect, then run extended stress and profile the measured coordination penalty. Keep the original path as default. No Toolkit implementation or new backend is included.
