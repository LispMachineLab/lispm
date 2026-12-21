# RMR IV Complete · validation record

16 December 2026. Darwin 27 arm64, SBCL 2.6.11, Emacs 31.1. Provisional only. The combined --gui run exited nonzero. The additional credit test and expanded peer checks were run separately. No clean end-to-end run.

| Acceptance gate | Decision | Evidence or gap |
|---|---|---|
| Coordinated governance | PASS | Two participating kernels, eight-slot admission, death and drain, blocked-credit cancel and timeout. Scope is session dispatch only |
| Independent core desktop and application lifecycle | FAIL | Desktop, status and Finder subset work independently. General application launch and lifecycle still depend on the primary |
| Multiple application surfaces | ENVIRONMENT-BLOCKED | Retained state tested, actual GUI input and rendering blocked |
| Unified IPC lifecycle | ENVIRONMENT-BLOCKED | Filesystem bind denied. Private links tested separately |
| Existing RMR behavior | PASS | Original 14 and extended 20 ERT passing within tested configuration |
| Original AppKit and interaction | UNVERIFIED | Original default preserved. Visual and interactive parity pending |
| Critical defects resolved | UNVERIFIED | Targeted fixes covered, native failure paths outstanding |
| Compatibility dependencies documented | PASS | See RMR-IV-Closure.md |
| Integrated startup, shutdown and recovery | ENVIRONMENT-BLOCKED | Private host restarts tested. Full retained launcher needs filesystem listener |

## Regression evidence

Original RMR 14/14, extended 20/20 including the original cases. Includes admission, starvation, dependencies, parallelism, cancellation, deadlines, worker crashes and audit. Scheduler 6/6 (33 checks), private 13/13, router 4, channel check, session 1, launch 6, IV integration 3 and smoke 2 passed. Retained 8/8 and peer ERT 5/5 passed including capacity, stale resize, focus, visibility, reconnect, protocol bounds and history. Two kernels with ten IO workers each submitted twelve waits each. Peak eight leases, surviving peer progressed after kill. Holding every lease separately exercised deadlines and cancellation. Private host test killed broker twice and checked snapshot, selection and old process removal.

Full kernel 109/111, 1845 checks reported, two Unix socket errors. Editor 66/67, agent socket missing under bind restrictions. Filesystem lifecycle 2, IPC 7, LDS 4 and desktop 4 remain blocked by EPERM (17 total), plus host-filesystem and graphical. No filesystem passes inferred from socketpairs. Emacs 32 guard exited 2 with 31.1. Startup, shutdown, mouse, keyboard, menus, icons, application launching and display recovery on 32 remain unverified.

Real batch primary SIGSTOP 60.002 s. 60 input/poll/SVG decode samples p50/95/99 3.116/4.992/5.502 ms. Home and back in separate Finder, worker echoes 0.547 and 0.311 ms. Desktop recovery 457.55 ms and LDS recovery 972.56 ms. No physical presentation timing. Graphical fixture uses synthetic events and forced redisplay, separate from broker crash tests.

## Performance

Five alternating rounds per configuration. Median jobs/s, startup ms, heap bytes, timeout response ms and pooled p50/95/99 milliseconds. Each configuration rejected 16 in the overload probe. Timer intervals are a service proxy only.

| Build | jobs/s | startup | heap | timeout | echo | timer |
|---|---:|---:|---:|---:|---|---|
| 0c11a3a |308.464|14.389|43201328|1000.251|.097/.432/.570|5.015/5.099/5.173|
| eeb1521 |308.183|14.261|43277632|50.425|.108/.456/.541|5.023/5.160/5.182|
| Complete local |308.133|15.577|43289968|50.284|.101/.406/.538|5.023/5.117/5.184|
| Complete governed |303.926|15.531|43289968|50.329|.168/.466/.637|5.015/5.101/5.226|

Governed throughput fell 1.38% versus eeb1521 and echo p99 rose 0.096 ms. The local path was nearly flat in throughput. Slot probing adds work. No causal breakdown or significance established.

90.771 s private mixed run, 24 rounds with clang compilation, clangd checks, searches, Codex session scans and waits. 336 jobs, zero errors, 1076 concurrent broker batches of five waits. No live model inference. app.list .329/.628/.937 ms, wait batches 42.294/43.095/62.695 ms. Queue total 13,392,557 µs across 9050 dispatches, max 252,553 µs. GC aggregate 79 ms. Median sampled kernel CPU 5.685%, child CPU 105.532 s, maximum child RSS 103464960 bytes, not combined memory. Peak sampled slots 6. Private startup/shutdown 344.97/10.25 ms. Extended soak, leak exclusion and real agent contention remain open. Raw observations in runtime/lds/results/complete.

## Reproduction

From source root in a logged-in macOS session with Xcode tools, clangd, SBCL, Python, existing LispM caches and graphical SVG Emacs. Adjust the binary path. Use a disposable test profile. Keep the validator in its repository location.

~~~sh
make -C runtime/kernel all compile
sh runtime/iv/build.sh
LISPM_EMACS=/Applications/Emacs32.app/Contents/MacOS/Emacs LISPM_SOAK=1 sh runtime/lds/validate-macos.sh --emacs32 --gui
~~~

For history comparisons clone the bundle with git clone -b work/lds-independent LispM-RMR-IV-Complete.bundle review and run sh runtime/lds/compare.sh ../fresh-results from review. Use a new output directory. Check exit codes and each suite independently. A failed bind probe requires rerunning outside the restricted executor.

Manually compare normal and retained launcher paths in both versions of Emacs. Check startup, menus, SVG, M-x, mouse, typing, app launch and quit. Select multiple surfaces, hide, resize and destroy them. During suspension check Home and Finder, then confirm no delayed duplicate action on resume. After quit check child PIDs and session sockets, restart and repeat. Capture actual input-to-screen timing separately. Do not approve release based solely on automated results.
