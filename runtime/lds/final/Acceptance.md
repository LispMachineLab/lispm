# Functional independence review
Base 2fdd3d4d8076f8112ca157dabf9c68d310229f62. Review only. Freeze and Stable gates FAIL. RC in the archive name identifies the requested artifact. Use runtime/lds/rc/RMR-IV-Installation-Recovery.md with a fresh destination LispM-IV-FinalRC. Compatibility is still default. Retained tests require an unrestricted graphical Terminal with dependencies and GNU Emacs 31.1.

    sh runtime/lds/validate-macos.sh --gui
    LISPM_LDS=retained sh "Start LispM.command"
    LISPM_EDITOR=manual LISPM_LDS=retained sh "Start LispM.command"

Manual mode skips the initial primary and opens Finder. No initial desktop projection until a publisher exists. In viewer use C-c m (original lambda menu in host), C-c e (open editor), C-c f (Finder), M-x iv-system-settings, iv-app-manager, iv-application-open and iv-system-shutdown. Close applications and respond to all save prompts. Verify actual menus, focus, dialogs, IME, save refusal, clean restart, install and rollback manually. Avoid concurrent preference edits. Emacs 32 deferred.

| Acceptance dimension | Decision and evidence |
|---|---|
| Process separation | PASS for disposable batch children and actual separate Lisp app host |
| Lifecycle | PASS batch refusal, crash, reopen, normal exit, second reopen and cooperative shutdown. UNVERIFIED actual save dialogs |
| Functional | PASS batch Finder open/create/rename/back, notes save, chooser listing, settings write, menu construction, four runtime fixtures. FAIL complete desktop independence, original full desktop and optional commands still primary-dependent |
| State | PASS model focus, hit testing, resize, hide/restore, stale incarnation, take once, re-registration. FAIL exclusive global authority over preferences and all physical frames |
| Runtime | PASS isolated batch Elisp, Hybrid, SBCL, Native. UNVERIFIED native IME, selection, extensions and optional packages |
| Fault isolation | PASS private service restarts, separate host persistence and primary death tests. ENVIRONMENT-BLOCKED integrated filesystem broker and session recovery |
| Regression | PASS 14/14 RMR, 20/20 native RMR, Finder 17/17, Stickies 16/16, Apps panel 13/13, original guide batch, retained and mixed workload |
| Full suites | ENVIRONMENT-BLOCKED SBCL 111 tests 1845 checks 2 EPERM errors, Emacs 66/67 missing reconnect socket. 17 listener cases plus app/host/session blocked by AF_UNIX EPERM. TCP probe passed |
| Native GUI | ENVIRONMENT-BLOCKED graphical suspension failed at bind, Guide GUI probe exited -6. No visual pass |
| Stability | UNVERIFIED long soak, whole-session footprint, FD and orphan freedom. Existing tools retained. No hard CPU/RAM limit |

The full native run was started during incremental development. Later focused rechecks cover changed paths in raw/recheck.log, frames-final.log and session-final.log. The latter runs separate fresh app fixtures after primary death, not the same live GUI host. The 60s suspension ran actual batch programs and private IPC. Its menu checks built items, never clicked them. No simulated GUI or filesystem passes. Native validator must be repeated on final revision.
