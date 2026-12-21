# RMR IV acceptance gates · 16 December 2026
Review build with requested RC artifact filenames. Not Stable and not an accepted RC: planned application and presentation architecture still has incomplete functionality beyond environment-blocked tests. Do not freeze interfaces yet. Input ZIP SHA-256 8f24cdedf94e451c1de8544da97ec33d0d0a8fd127f649698144678c7f1d47d4; verified ZIP revision efc222541d7b88bb8376d1cf63ade30ca0db0ebd. Source archive Git comment, bundle and ARM release REVISION identify final output.

| Gate | Status | Actual evidence |
|---|---|---|
| Build, ARM64 kernel/monitor, launcher isolated import | PASS | Focused script; Mach-O arm64; GuideFix import intact |
| RMR original ERT + native suite | PASS | 14/14 and 20/20; 6 Lisp tests, 33 checks |
| Full kernel | ENVIRONMENT-BLOCKED | 111 tests, 1845 checks, 0 failed, 2 errors bind EPERM |
| Full Emacs kernel ERT | ENVIRONMENT-BLOCKED | 66/67, daemon socket absent on reconnect; bind denied |
| Filesystem IPC/LDS/Desktop tests | ENVIRONMENT-BLOCKED | 17 cases: 2 lifecycle, 7 IPC, 4 LDS, 4 desktop, all failed at bind |
| Host/application/session filesystem integration | ENVIRONMENT-BLOCKED | listener bind EPERM; no registration/reconnect success asserted |
| Independent service recovery, retained scenes, credit and timeouts | PASS | private socketpair only; host restart, governance, credit-timeout, 5 peer tests |
| Editor lifecycle (batch) | PASS | real disposable subprocesses; injected refusal, crash/reopen, host restart, clean exit; no filesystem IPC |
| Full native session lifecycle / actual save dialog | UNVERIFIED | new filesystem test and graphical manual gate |
| Shared app host four runtimes, stale acknowledgement, persistence | PASS | batch fixture and private IPC tests; not native GUI or full auth acceptance |
| Original Finder/Stickies/App Manager regression | PASS | 17/17, 16/16, 13/13, respectively |
| Application independence / settings/system menu / optional packages | FAIL | original global settings/menu and optional app paths still primary-dependent; explicit Apps panel experimental |
| LDS multi-surface model, recovery and stale input | PASS | private model/service tests only |
| General application buffer rendering, native focus/movement/menu parity | FAIL | retained SVG projections are not arbitrary application buffers; native frames remain separate; parity not implemented/verified |
| SIGSTOP 60s batch | PASS | 60.002s private socketpair services, not graphical |
| SIGSTOP 60s graphical | ENVIRONMENT-BLOCKED | listener bind failed before rendering |
| NS Guide graphical crash regression | ENVIRONMENT-BLOCKED | probe -6; plain -Q GUI also -6; cannot establish actual fix |
| 90s mixed soak | PASS | 350 tasks, zero task errors/timeouts; private path only |
| 1h/6h/24h and whole-session idle below 1 GB | UNVERIFIED | duration choices; ps EPERM; no full-footprint measure |
| Benchmark kernel baseline comparison | PASS | 5 runs/config; no GUI performance inference |
| Concurrent real AI agents/local inference | UNVERIFIED | compile/index/background fixture only |
| Native installation/rollback | UNVERIFIED | package checks/probe results separate; real GUI use needs native acceptance |
| Emacs 32 | UNVERIFIED | explicitly deferred outside scope |
| Architecture Freeze | FAIL | see remaining mandatory dependencies and native validation gates |

No new scheduler, Swift desktop, SDK, GC changes or Toolkit. See architecture and application matrix for honest boundaries. The validator has nonzero exit for blocked gates. An error is not a pass; do not substitute private IPC for filesystem tests. No production data was signaled in the tests.
