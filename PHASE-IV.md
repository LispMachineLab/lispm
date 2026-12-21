> **Original desktop preservation update:** The default launcher now starts the original LispM Desktop in its own supervised Emacs runtime. The retained SVG viewer is a diagnostic only. See [current acceptance and native comparison](runtime/lds/desktop-preservation/Acceptance.md) for startup, independence boundaries, and validation. Earlier launch descriptions below are historical.

For the application review build start with [Applications.md](runtime/lds/Applications.md) and [Application-Tests.md](runtime/lds/Application-Tests.md). Earlier reports are historical.

Current provisional status and installation guidance are in [RMR-IV-Closure.md](runtime/lds/RMR-IV-Closure.md) and [RMR-IV-Validation.md](runtime/lds/RMR-IV-Validation.md).

# LispM RMR IV · pre-native Emacs desktop · 2026-12-16
See [RMR IV release instructions](runtime/lds/RMR-IV-Release.md) and [test results](runtime/lds/RMR-IV-Tests.md) for the latest milestone. Earlier sections below describe historical builds.

See [LDS validation and current results](runtime/lds/LDS-Validation.md) for the experimental retained desktop, two-process launch and graphical suspension procedure. The geometry-only description below applies to normal startup.

The primary environment is the existing GNU Emacs LispM desktop. The launcher still opens its init directory. No graphical shell was imported. See [measurements](runtime/iv/results/pre-native/REPORT.md) and the machine-readable samples beside them. Earlier preview notes below are historical.

## Provenance and recovery

The matching local Documents archive was 84,846,602 bytes, dated 08:11, SHA-256 03f0d2b7faacb2759548cb1c993af752e5b07d0abe6a3289c745eee5ab1c103c. The attachment transfer host was unavailable, so the remote digest could not be compared. The archive's embedded HEAD was 12af57124a22c32c90159c4ac1becbf69009ecc5. Its release REVISION identified 09be21f. All tracked files of that release were present. Only .gitignore and runtime/iv/router.py differed, and eight new source/test files were added under runtime/ipc, runtime/desktop and runtime/lds.

Checkpoint 78444e36a286012d83956f7f4dd075d3e27408f7 (tag pre-native-input) preserves that source on top of the existing pre-native history. The original ZIP remains intact. Profiles, downloaded packages, nested Git data, caches, previous binary builds, a backup tarball, old release checksums and local editor settings are excluded. The release's runtime/launch/release/REVISION identifies the packaged commit. Restore separately with git worktree add --detach ../IV-original pre-native-input in a checkout with the tag. The later AGENT.md is historical context only. No license change or dependency vendoring.

## Build and install

Use Apple Silicon macOS, Xcode command-line tools, Python 3.9+, SBCL, and graphical GNU Emacs with SVG and the normal LispM dependencies. SBCL must be available on PATH for the experimental desktop service. From a source checkout run

~~~sh
make -C runtime/kernel all compile
sh runtime/iv/build.sh
sh runtime/iv/check-pre-native.sh
sh "Start LispM.command"
~~~

The focused check needs cached dependencies. Override LISPM_DEPS, BROWSER_SRC and AUTH if they live outside the standard LispM paths. Use LISPM_EMACS to select a graphical Emacs binary. First launch still uses the normal LispM profile. Do not run two versions against shared application data at once.

For the arm64 distribution, enter the extracted LispM-IV folder and choose a new location. This development build has no Developer ID notarization.

~~~sh
shasum -a 256 -c runtime/launch/release/SHA256SUMS
sh install-phase4.sh "$HOME/Applications/LispM-PreNative-IV"
cd "$HOME/Applications/LispM-PreNative-IV"
sh "Start LispM.command"
~~~

For rollback, quit the new session and use the previous launcher. To disable the mirror alone use LISPM_LDS=0 sh "Start LispM.command". To reproduce the package from Git run python3 with the absolute path to runtime/iv/package.py from an empty output directory after building. Homebrew SBCL license files are required.

## Implemented

- Existing enabled kernel adapters negotiate v2 and v3 before attaching workload policy. Direct submissions, existing graphs and .lapp context remain intact. Direct compiler/build argv use org.lispm.build / compute, clangd, rust-analyzer and sourcekit-lsp use org.lispm.language / foreground, other exec uses org.lispm.tools / io. Shell wrappers are opaque. HTTP, model streams, search and session scans use separate http/io, agent/agent, search/io and sessions/index contexts. Owner, generation, timeouts, cancellation and callbacks remain with each adapter. The existing capacity fallback to local execution remains possible. Desktop-specific direct submissions and arbitrary Elisp are outside the policy. Long streams in the agent group share a two-job running threshold.
- Unified IPC v1 passes request timeout to the SBCL scheduler as TTL while retaining broker cancellation. The socket reader uses the protocol line limit. The private transport supplies one connected socketpair endpoint per child, with a new pair on client reconnection. The inherited descriptor option is single-use. Existing filesystem-socket and legacy router interfaces remain. RMR broker methods remain wait, echo and stats.
- LDS validates grid limits before allocation, resizes presented grids, resets composition on geometry changes and coalesces excessive damage to a full display. The monitor build now creates Contents in a fresh checkout. The package guard includes the supplied service directories and .gitignore.
- The original SDK and Launch Services registry, installer, trust prompts and rollback remain as supplied. See runtime/launch/BUNDLES.md. No new application format.

## Experimental

runtime/iv/heartbeat.el starts a private metadata mirror asynchronously. One snapshot can be outstanding. A one-second timer samples the selected frame, with a ten-second acknowledgement timeout and up to four launches per Emacs session. A private broker connects the existing SBCL desktop service and LDS. Only geometry and cell dimensions leave Emacs. The mirror uses a generic window with no file names or contents. An interrupted mirror is reconstructed from current geometry. It never restores or executes user actions. The editor retains its own original worker kernel. The mirror starts no duplicate worker pool. The standalone broker's RMR pool remains separate.

The mirror models one frame. It does not render Emacs glyphs, forward input, mirror every window or maintain graphical responsiveness during an Emacs stall. No menu, keymap, startup screen, SDK or theme source changed. Extra process startup and memory cost for the mirror have not been measured. Focus, appearance, window motion and M-x still need live verification.

## Verified and open results

Native macOS arm64, SBCL 2.6.11, Emacs 31.1. No Emacs 32 run. Original RMR 14/14 and Phase II 20/20 (includes those 14) passed before and after. Native baseline 6 tests / 32 checks. One rerun exposed a deadline fixture race when the 30 ms job could be dispatched before the blocker. The fixture now checks the first job's emitted chunk before submitting the queued job, retaining all TTL values. Final 6 tests / 33 checks passed including five repeat runs. Final focused run observed 3.097 ms worker recovery and 71.563 ms disposable kernel crash to next completion. Monitor 100 echoes, broker-to-kernel p50/p95/p99 0.099/0.112/0.129 ms.

Socketpair transport 13/13 including desktop, suspended disposable batch editor, recovery, LDS resize, epochs and RMR service. Router 4/4, inherited channels passed, watchdog 1/1, launch 6/6, Emacs integration 3/3, desktop batch smoke 2/2. Authentication and dictionary setup were unavailable in the disposable profile. The desktop smoke explicitly enables the kernel in batch mode.

The full Lisp suite reported 111 tests, 1,787 checks and 7 bind errors. The offline subset passed 104/104. Full Emacs ERT returned 60/67 with 7 bind errors. The filesystem-socket suites (7 IPC, 4 LDS, 4 desktop) could not start their listener under EPERM. The inherited tests exercise the services separately. The optional Monitor GUI check timed out after 9 seconds with macOS service errors. The stopped batch editor probe passed. Neither a live graphical soak nor concurrent remote AI agents were verified.

Run the following from the repository root on an unrestricted graphical Mac, with disposable profiles for tests. Repeat the ERT checks with an Emacs 32 executable first on PATH.

~~~sh
make -C runtime/kernel test-lisp
make -C runtime/kernel test-emacs LISPM_AGENT=../../agent/lisp LISPM_UI=../../sdk LISPM_AUTH=../auth
python3 -B runtime/ipc/test_ipc.py
python3 -B runtime/lds/test_lds.py
python3 -B runtime/desktop/test_desktop.py
python3 -B runtime/iv/test_gui.py
sh runtime/iv/reproduce.sh ../iv-measurements
~~~

The last command requires Git history and the checkpoint tag. For an extracted source tree run make -C runtime/kernel bench-rmr and LISPM_KERNEL_PROGRAM="$PWD/runtime/kernel/build/lispm-kernel" emacs -Q --batch -L runtime/kernel/lisp -l runtime/iv/mixed.el. The historical wait throughput drop from 307.17 to 290.28 jobs/s did not reproduce in the alternating same-image comparison. Mixed probe p99 fell from 1.450 to 0.887 ms while the median maximum queue delay rose from 20.08 to 150.93 ms. Retain the limits pending longer measurements.

## Previous proposed task

Measure a real graphical session with and without the mirror. Add stable per-frame IDs and explicit creation, resize and removal events with bounded resynchronization. Keep Lisp authoritative. Then evaluate a shared RMR endpoint for trusted clients, with cancellation and crash isolation, before enabling it by default.

---

# LispM Native RMR IV · engineering preview for Apple Silicon

This build adds independent native execution and session monitoring. Full desktop independence remains incomplete. The original shell still runs inside Emacs. Keep Phase III installed.

## Install and run

Use a recent macOS arm64 system with graphical GNU Emacs 30.1+ with SVG, existing LispM prerequisites and Python 3.9+ including /usr/bin/python3 from Apple developer tools. The build was compiled on Darwin 27.2 arm64. Earlier macOS versions are unverified. This development build has no Developer ID notarization. First desktop launch may need the usual login, packages and network access.

From the extracted LispM-IV folder run

~~~sh
shasum -a 256 -c runtime/launch/release/SHA256SUMS
sh install-phase4.sh
cd "$HOME/Applications/LispM-RMR-IV"
sh "Start LispM.command"
~~~

The installer verifies a new tree and exercises the Swift and SBCL binaries before renaming it into place. It refuses an existing destination. The original desktop uses normal user settings and application data. Avoid parallel writes from other releases. Quit and reopen the Phase III launcher for rollback. No configuration migration is required.

Open RMR Monitor.command separately for a native window independent of the desktop. Run probe submits a bounded wait and displays the observed duration. Cancel targets the newest outstanding request. Statistics belong to this private probe kernel only. To register the example with the existing desktop, optionally run the following from the installed folder and refresh application discovery.

~~~sh
python3 -I runtime/launch/lapp.py install runtime/iv/Monitor.lapp
~~~

Phase III's trust prompts, data directories, updates and rollback still apply. See runtime/launch/BUNDLES.md. Installing a bundle changes the shared registry. The standalone command requires no registration.

## Architecture and compatibility

Upstream LispMachineLab/lispm revision 0c11a3a5ce3f2e6dd565304c4606b0e41c8c5614. Branch feature/native-rmr-iv forks Phase III ed4d45cfd4884459b9b222d089e4e94183bd9da7. Input ZIP SHA256 8e6c642fd1a61c39f6d385424ce2e5c82d98df18fca5f59589b93d2eaf7f1544 matched the local release. See runtime/launch/release/REVISION and phase4.mbox. Historical reports in runtime/launch/release describe Phase III.

desktop/macos/launcher.c replaces itself with Emacs. The existing display.m exports Emacs layers and app.m hosts them and forwards input. The standalone Elisp bridge handles event routing. sdk/lispm-kit-app.el depends on buffer rendering, reactive stores, navigation and Elisp hooks. The original launcher, shell, menus, Finder, editor, focus, dialogs, shortcuts, timers and application callbacks therefore still require a responsive Emacs. No changes to their rendering, assets or public API were made. A frozen Emacs still freezes these paths. Replacing them requires a renderer and input backend for those semantics and verified interaction parity.

Start LispM.command launches a Python observer. After initialization an Elisp timer touches a private file every five seconds. The observer reports silence after 60 seconds initially or 20 seconds after activity, and logs resumption and exit in Logs/session-iv.jsonl under LISPM_APP_HOME or ~/.lispm/user. Sleep or long synchronous calls can trigger a warning. There is no forced restart of the editor. Direct Emacs launches bypass this observer. Existing services retain Phase III supervision.

The Monitor owns its AppKit event loop, window geometry, focus, controls, metrics and 256-line history. Channel.swift reads events off the main thread, synchronizes one UI delivery at a time and bounds outstanding writes at 32. The Swift application uses public AppKit controls and the existing console icon. This is one native application, without a generic LispM widget renderer, shared desktop state, native shell, automatic failover of legacy windows or system-wide Launch Services registration.

## Client interface

Invoke python3 -I runtime/iv/router.py with piped stdin and stdout. For multiple clients the trusted parent passes up to eight inherited socketpair descriptors as arguments such as org.example.app=4. See test_channels.py. Only give each child its own peer. Each connection gets a separate owner and request map. Identity relies on the spawning parent and descriptor possession. There is no network listener, hostile-code sandbox or global service registry. A separate router creates a separate SBCL pool. The desktop does not currently share that pool.

Send UTF-8 JSON objects one per line up to 4096 bytes. Use positive 31-bit integer IDs, unique until completion. Example Common Lisp client using a connected character stream

~~~lisp
(write-line "{\"op\":\"wait\",\"id\":1,\"value\":500}" stream)
(finish-output stream)
;; Read and decode newline events in a separate reader.
~~~

Swift clients call Channel.connect with the absolute router script and a main-queue callback, then post dictionaries. Operations include discover, echo and wait (integer 0–30000, milliseconds for wait) and cancel using the target ID. Echo is a completion probe. No arbitrary kernel forms cross this boundary. Events carry state and id. ID zero denotes session transitions or aggregate stats every two seconds. Correlated completions carry elapsed_ms. Saturated, duplicate, invalid, unknown and unavailable signal rejected requests. A busy cancel leaves the original outstanding. Per-client limits are 16 pending and 64 outgoing messages. Slow clients are disconnected. Disconnect requests cancellation without guaranteeing immediate termination.

One router supervises its own disposable SBCL process. Missing output for eight seconds or outstanding work beyond 40 seconds triggers recovery of that pool, affecting its other clients. Pending operations are marked lost and never replayed. Delays are 250, 500 and 1000 ms. A fourth failure within 60 seconds opens the circuit. Relaunch Monitor to reset. The router itself has no automatic replacement. The existing protocol, worker scheduling and application budgets are described in runtime/launch/ARCHITECTURE.md.

## Build and validation

From a clean Git checkout with SBCL, Xcode and Python use

~~~sh
make -C runtime/kernel all compile test-native-rmr
sh runtime/iv/build.sh
python3 -B runtime/launch/test_launch.py
python3 -B runtime/iv/test_router.py
python3 -B runtime/iv/test_session.py
python3 -B runtime/iv/test_channels.py
runtime/iv/Monitor.lapp/Contents/Monitor --probe
python3 runtime/iv/test_gui.py
~~~

To package from Git history run python3 runtime/iv/package.py in an empty output directory using an absolute script path. Requires Homebrew SBCL notices. The ZIP includes generated binaries separately from the patches.

See runtime/iv/results. Baseline and regression runs passed 6 native tests (32 checks) and 20 ERT tests. Two batch desktop checks and six launch tests passed. Four router tests exercise two owners, cancellation, disconnect, pressure, malformed operations and four forced kernel exits. The observer test uses a synthetic heartbeat pause and recovery. The inherited descriptor test exercised discovery and simultaneous use. Exhaustive protocol validation, full upstream suite, long soak, application parity and complete watchdog fault coverage remain outstanding.

A single run of 100 sequential Swift probes recorded broker submission to SBCL reply p50/p95/p99 of 0.129/0.157/0.169 ms. With a disposable batch Emacs stopped, the same probe recorded 0.130/0.157/0.171 ms. These measurements exclude Swift transport and rendering. No speedup or GUI latency claim follows.

Acceptance A and E are only partially checked via unchanged UI sources and batch tests. B and C are unmet for the desktop. The native GUI self-test timed out after nine seconds with macOS service connection errors before the launch callback was observed. There is no verified native window interaction or visual comparison. The suspension test stops only its own batch Emacs. D is verified for isolated router restart and synthetic observer resumption only. Actual desktop recovery and independent desktop operation have not been demonstrated.

## Definitive closure review (post-GuideFix)

See [current architecture](runtime/lds/rc/RMR-IV-Architecture.md), [acceptance](runtime/lds/rc/RMR-IV-Acceptance.md) and [installation/recovery](runtime/lds/rc/RMR-IV-Installation-Recovery.md). Older IV reports are historical. RC-named artifacts are for engineering review, not a Stable release or a completed Architecture Freeze. Emacs 32 is deferred.
