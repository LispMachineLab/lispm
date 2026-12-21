# LispM RMR IV · Independent desktop surface

Apple Silicon macOS · 16 December 2026 · base b7d44f4993917cdfb93bfdfa4e72f62797aa058d, tag lds-base-b7d44f4.

## What runs independently

This experimental path exports one visible LispM desktop surface. The existing desktop Lisp computes artwork, icon geometry, navigation order and selected/unselected variants. LDS composes those layers in a separate service. A second GNU Emacs process started with -Q presents SVG and handles pointer clicks, double-clicks, arrows, Tab, Return and related desktop bindings. It loads no LispM applications. While the main editor is stopped the retained desktop can still change selection. Opening an application goes through the owner's existing lispm-desktop-open and requires a live desktop. Standard startup, M-x, other windows, menus, native RMR scheduling, SDK and .lapp code are unchanged.

The viewer is an additional window. It cannot edit documents or run arbitrary Lisp while the original process is stalled. Genera listener interaction, drag operations, menus, other application surfaces, multi-frame consistency and pixel parity on a physical display remain open. A surface with no icons provides no independent icon actions. Wallpaper references need the same local files. The SVG comparison covers the Platinum fixture only. There is no Swift desktop.

## Build and try

Run from the extracted source root. Use Xcode command line tools, Python 3.9+, SBCL and graphical GNU Emacs with SVG support. The tests use locally cached LispM dependencies. Set LISPM_DEPS, BROWSER_SRC and AUTH if they differ from the defaults in validate-macos.sh. Optional rsvg-convert enables the PNG comparison. Keep only one primary session using the normal profile.

~~~sh
make -C runtime/kernel all compile
sh runtime/iv/build.sh
export LISPM_EMACS=/Applications/Emacs.app/Contents/MacOS/Emacs
python3 -IB runtime/lds/launch.py
~~~

Bring the original desktop into view. For the icon test use the built-in Platinum look. The experiment launches the original init directory with the retained bridge in place of the geometry mirror. It has its own private Unified IPC broker and LDS service, without a second worker kernel. The normal session watchdog wrapper is bypassed. Close the primary normally to end the experiment. Closing the viewer leaves the editor running. The supervisor does not kill a live user editor on service failure. For ordinary startup use the existing launcher instead.

~~~sh
sh "Start LispM.command"
~~~

The arm64 ZIP includes the existing kernel and Monitor. In its extracted LispM-IV directory, choose an unused destination. Local developer build, no notarization.

~~~sh
shasum -a 256 -c runtime/launch/release/SHA256SUMS
sh install-phase4.sh "$HOME/Applications/LispM-LDS-IV"
cd "$HOME/Applications/LispM-LDS-IV"
python3 -IB runtime/lds/launch.py
~~~

## Native validation

Use Terminal in a logged-in macOS session with permission to create listeners. The full script continues after individual failures and exits nonzero for incomplete suites. It creates disposable profiles, selects the same executable for batch and GUI, and defaults MACOSX_DEPLOYMENT_TARGET to 14.0 for this run. Override that variable to test another target.

~~~sh
sh runtime/lds/validate-macos.sh --gui
LISPM_EMACS=/Applications/Emacs32.app/Contents/MacOS/Emacs sh runtime/lds/validate-macos.sh --emacs32 --gui
~~~

For Emacs 32 supply the actual absolute executable. The major-version check rejects fallback to 31. Without --gui only the non-graphical checks run. The graphical run includes a separate 60-second batch control, so allow several minutes. Do not interact with the two disposable windows. The GUI probe checks distinct direct child PIDs, visible frames and a rendered SVG. It stops only its own primary child, checks the OS process state, triggers bound keys in the viewer, checks SVG hashes, rejects offline activation, kills LDS at 30 seconds and checks restored selection and another redraw. It resumes the editor in a finally block after at least 60 seconds on success, then checks a modified buffer, selection convergence, absence of replay and a fresh activation. The test intercepts open to count calls. It uses a real LispM desktop fixture with synthetic key dispatch. It cannot establish actual screen pixels, physical input or a full logged-in desktop workflow. Also verify mouse hit targets and visual alignment manually.

The script runs full SBCL and Emacs tests, the original IPC, LDS and desktop filesystem suites, and ipc/test_lifecycle.py. The latter checks a real private listener, 0600 mode, duplicate bind refusal, successful ping, abrupt disconnect, session epoch advance, rebind and preservation of a replacement file. Broker endpoints now require a user-owned private parent. An existing socket is never automatically removed on startup. After an unclean shutdown choose a fresh private directory. Closing checks socket identity before unlinking. The slow-reader regression now pauses reads and drives bounded output pressure instead of waiting indefinitely for EOF.

## State and failure semantics

Only the opt-in service registers scene.install, scene.poll, scene.input, scene.pulse and scene.checkpoint. JSON is compressed and base64 encoded for the existing IPC line limit. The adapter accepts one request at a time, up to 2 MiB before compression and 112000 encoded characters. This is a trusted local session. Do not expose the broker to other users. The role filters in the adapters are not an authentication boundary.

Each install gets a fresh scene ID. Input must match the scene and sequence. A viewer requests SVG only for changed revisions. Navigation stays local to LDS. The editor pulses every 250 ms when visible. After 1.5 s without a pulse LDS reports unavailable. Activation is single-use, expires after 750 ms and is discarded on changed selection. Viewer input is limited to 16 events with a 500 ms queue lifetime. The supervisor samples state every 400 ms in memory, with up to three LDS restarts per minute. Restoring changes the scene ID and drops commands. The most recent uncheckpointed change can be lost. Adapter reconnect uses backoff. Loss of the supervisor or broker requires a new session. A new primary drawing supersedes the previous scene.

## Measured locally

macOS arm64, SBCL 2.6.11, Emacs 31.1. Original RMR ERT passed 14/14 before and after. Extended ERT passed 20/20 including the original 14. Native RMR passed 6 tests and 33 checks. Private IPC passed 13/13. Router 4/4, channel probe, session 1/1, launch 6/6, integration 3/3 and smoke 2/2 passed. The kernel build target, Lisp byte compilation and Monitor build completed. The normal desktop and kernel source are unchanged.

New endpoint ERT passed 3/3. Retained service tests passed 5/5 over inherited socketpairs, including stale rejection, reconnect, recovery, invalid updates and subprocess transport. The composited SVG matched original unselected, Home and Editor output byte for byte. Rasterization via rsvg-convert produced different PNG hashes on selection. During development a fixture encoded missing wallpaper as an empty object. Using the same JSON null encoding as the actual adapter corrected all five failing setups.

A disposable batch Emacs exported the Platinum desktop and was confirmed stopped via waitpid for 60.001 s. The service was killed halfway through, recovered automatically, and the editor resumed. For 60 samples at one per second, input through Unified IPC plus poll and SVG decode took 2.841 / 5.346 / 5.682 ms at p50 / p95 / p99 (nearest rank). A second run took 2.910 / 5.122 / 5.485 ms. The interval excludes GUI rasterization, viewer timer delay, recovery waiting and device latency. These development measurements used socketpairs and predate the optional wallpaper URI change. With the final code and Emacs.app in batch mode, suspension lasted 60.004 s and p50 / p95 / p99 were 3.357 / 5.214 / 5.676 ms. The prior geometry mirror had no matching interaction path. No comparative speedup is claimed.

The sandbox denied AF_UNIX and loopback TCP bind with EPERM. Full SBCL reported 111 tests, 1787 checks, zero failed assertions and seven bind errors. Emacs returned 60/67 with seven bind errors. Emacs.app initially also had three native trampoline compiler errors from an invalid 18.0 deployment target. Setting 14.0 removed those three errors on rerun. All 15 original filesystem tests plus two lifecycle cases stopped at bind. No filesystem integration pass. The GUI probe stopped at listener startup before launching its windows. Emacs 32 was unavailable.

Next priority is the unrestricted graphical run and actual pointer and display comparison, followed by stable per-frame IDs and independent handling of further original Lisp surfaces. Keep the experiment opt-in pending these checks.
