# Focused verification · macOS arm64 · 15 December 2026

The original Phase II source at 52f90aa matched the attached ZIP across tracked files. A new worktree was built with SBCL 2.6.11, Emacs 31.1 and Python 3.9.6. Earlier upstream and Phase II reports describe those releases only. See the local log excerpts with user paths removed.

| Test | Result |
|---|---|
| Native scheduler | Six tests, 32 checks passed. Includes bounded loss and keeping CPU work alive after I/O circuit opening. |
| Existing Phase II and Phase I bridge suite | 20/20 passed, including the 14 original cases |
| Application lifecycle | 6/6 passed. Includes CPU-limit configuration, heartbeat timeout, cancellation, actual native service restart, digest mismatch, path safety, interrupted swap, upgrade, rollback, data retention and audit rotation. |
| Desktop session smoke | 2/2 passed. Registered the three example apps in the original Applications folder and menu. Opened Notes via launcher, ran an asynchronous search, and confirmed the separate SBCL timestamp receipt. Tested admission, queue visibility, another application's progress and throttling. |
| Compilation | Modified Lisp modules compiled. Optional evil and exwm packages missing. |
| Kernel socket supervision | Local bind returned EPERM. Captured one retry, backoff and circuit opening with --restarts 1. Successful socket reconnection remains unverified. |

To reproduce use the commands in PHASE-III.md. For desktop smoke set LISPM_DEPS to your ELPA directory, BROWSER_SRC to the local lispm-browser/lisp directory and AUTH to the trusted local auth service executable. Run sh runtime/launch/smoke.sh. It uses temporary data, manually calls upstream mode activation and the bundle hook because batch Emacs skips them, dispatches callbacks explicitly and supplies yes only inside the trusted example test. Missing Hunspell dictionary, unavailable password entry and blocked Emacs server bind were observed. This does not verify GUI rendering, consent dialogs, automatic interactive startup, authentication, other platforms or file notification delivery. Phase II interactive use was reported by the owner. Phase III requires its own interactive check.

Comprehensive benchmarks, full upstream suite, large-scale stress, prolonged fault injection and 24-hour testing are deferred as requested. No performance comparison or 24-hour stability claim.
