# LispM RMR IV · architectural freeze and release validation

16 December 2026 · work/lds-independent · parent b7cf016 · tag iv-final-base preserves the input. The packaged REVISION and the Git bundle identify the output. The Final filename denotes the milestone. Native acceptance is pending. This report supersedes the single-surface LDS-Validation.md.

## Installation, upgrade and rollback

Use Apple Silicon macOS, Python 3.9+, SBCL on PATH and a graphical GNU Emacs with SVG. Development builds need Xcode tools. Install cached LispM packages as for the previous tree. The validator reads LISPM_DEPS, BROWSER_SRC and AUTH from the normal LispM cache by default. From the extracted arm64 LispM-IV directory run

~~~sh
shasum -a 256 -c runtime/launch/release/SHA256SUMS
sh install-phase4.sh "$HOME/Applications/LispM-IV-Final"
cd "$HOME/Applications/LispM-IV-Final"
sh "Start LispM.command"
~~~

Quit before starting the independent display path. This additional viewer is opt-in until graphical review. The launcher starts all services. No system installation or profile migration is required.

~~~sh
LISPM_LDS=retained sh "Start LispM.command"
~~~

Use C-c n in the viewer to select another retained frame and C-c f to request the original Finder in a separate frame. Return on Home while offline also requests Finder outside the test fixture. Main desktop keys stay unchanged. For the original path without even the geometry mirror use LISPM_LDS=0. Close the primary normally. The viewer requests a cooperative exit so an unsaved document may require attention.

Use a fresh destination for each upgrade. Back up your profile first. Do not share it between running versions. Quit all processes before switching to the old folder. To remove the new installation run sh runtime/lds/uninstall.sh inside it. This verifies the release and moves it to a private sibling backup. It refuses a checkout or damaged manifest. Keep the printed backup until rollback is no longer needed. User configuration stays outside the installation. No automatic downgrade of data formats.

## Native validation and Emacs 32 compatibility

From the source root run

~~~sh
make -C runtime/kernel all compile
sh runtime/iv/build.sh
sh runtime/lds/validate-macos.sh --gui
LISPM_EMACS=/Applications/Emacs32.app/Contents/MacOS/Emacs sh runtime/lds/validate-macos.sh --emacs32 --gui
~~~

Replace the second executable path with a real Emacs 32 installation. Run from Terminal in a graphical login without sandbox bind restrictions. The script selects the same executable for batch and graphical tests and rejects a wrong major version. It runs separate TCP and Unix probes, reports individual suites and returns failure if any fail. The two 60-second tests use disposable profiles. Leave the test windows alone. The GUI test checks direct child PIDs, visibility, changed SVG data and redraw counts, offline rejection, a Finder request, mid-stop LDS death, restoration, resumed buffer integrity and one freshly dispatched open. Key dispatch is synthetic. Check actual mouse clicks, double-clicks, scaling, menu parity, focus, M-x, startup, resizing, hiding, closing and reopening two frames and Finder manually. Check real applications on both 31 and 32. No Emacs 32 executable was installed. The version guard refused 31.1 as intended. No graphical or Emacs 32 pass is claimed.

## Architecture and application extraction matrix

| Component | Owner and interface | Independence, recovery and limits |
|---|---|---|
| Execution | SBCL kernel and existing lispm-kernel adapters, RMR v2/v3 negotiation, owner and generation, deadlines, cancellation, audit | OS workers progress independently. Lisp callbacks still require their event loop. The retained broker runs its own supervised worker kernel for rmr.echo, wait and stats. Its budget is separate from the primary session kernel. |
| Desktop state | SBCL desktop-service.lisp via org.lispm.desktop, session.attach, desktop.state.sync, app.register/launch/close/list, window and menu operations | Private JSON state and bounded restart attempts. Logical windows and launch requests are distinct from physical processes. The compatibility desktop retains actual menus and windows. |
| Finder | Original lispm-finder in the viewer loads through SDK lispm-ui. The IPC adapter requests app.launch and app.close for a fixed Finder ID. | Folder reads, navigation, history and selection can run without the primary. Finder is hosted by a second Emacs runtime. Its live history is volatile. File editing there is separate from the main buffers. Integrated desktop hooks and arbitrary app launching remain with the primary. |
| Retained desktop and Finder | Owner Lisp exports artwork and hit regions. LDS keeps SVG layers and selection. windows.el supplies stable IDs for a live window/buffer pair. | At most eight eligible windows. Frame visibility and dimensions follow the owner. The viewer reuses frames and polls revisions round-robin. Finder projection uses the original icons and selection model with approximate label geometry. No chooser, scrolling parity or folders over 128 items in the projection. |
| Stickies, developer tools, editor and other Elisp apps | Original buffers, hooks, undo, keymaps and AppKit | Remain in primary. Pure persistence and indexing can be separated later, with explicit version and conflict handling. No arbitrary buffer capture. |
| Clock, Counter, Notes and external .lapp | Existing launch registry, trust checks and supervisor | Existing independent processes and rollback retained. Registration does not grant arbitrary executable access through LDS. No new store or SDK. |
| Settings, build, monitoring | Original profile and Lisp customizations, existing RMR exec, search and scan adapters, Monitor and broker stats | Background processes continue while the caller stalls. Interactive configuration and callback delivery remain cooperative. No global admission across both kernel instances. |

## Interface baseline for RMR V

Unified IPC v1 uses newline-delimited JSON, service discovery, request IDs, bounded pending calls and queues, session epochs and timeouts. A private 0700 directory contains a 0600 Unix listener. Active names are never preempted and cleanup checks the inode. Stale paths require a fresh session directory. Workers use inherited socketpairs. These transports have separate tests. The private endpoint trusts processes running as the same user. Role filters are not strong authentication. Do not expose this broker to untrusted clients.

The retained service adds scene.sync and scene.catalog to install, checkpoint, poll, pulse and input. Sync sends the complete ordered live and visible sets and focus. Missing IDs retire surfaces. Install replaces a surface atomically with a new epoch. Poll by surface and revision omits unchanged SVG. On resize the owner installs new artwork. Events carry scene identity and exact sequence. Direction tables are supplied by Lisp. Selection changes invalidate pending opens. Editor operations expire after 750 ms, with offline detection at 1.5 seconds. The viewer bounds input at 16 and ages it out after 500 ms. Recovery restores per-surface artwork, focus and selection with fresh epochs, never queued commands. The supervisor samples every 400 ms. Recovery can lose the last change. A whole broker or viewer loss still requires session restart. Initial listener failure uses the original session path. The original desktop remains usable if display service recovery fails.

## Audit and known issues

The kernel download sentinel now handles terminal status once and rejects missing compressed files. Two test server threads now deliver listener errors to the suite instead of aborting SBCL. No scheduler or GC change. Synchronous service calls are kept outside the primary process filter. Checkpoint calls are serialized and can add delay with many surfaces. Supervisors cap restarts. No proof of absence of deadlocks, leaks or orphaned processes under extended stress. An unavailable viewer cannot be replaced automatically with live unsaved buffers. Physical focus, Finder history after viewer death, arbitrary application independence and cross-kernel resource contention remain open.

## License inventory

The repository LICENSE contains GNU AGPL v3. Preserve original source headers, attribution, build scripts and corresponding source with redistribution. The release includes the SBCL image and copies its COPYING and CREDITS. GNU Emacs, Python, locally cached ELPA dependencies, Apple SDKs and optional rsvg-convert are external. The existing Swift Monitor is built locally and remains separate from the desktop. No license changes. This is a source and packaging inventory. Per-file provenance of inherited art, generated runtime components and external packages, signing, notarization and distribution clearance remain unverified.

## Handoff

Freeze the interface above. First reproduce the complete native suite on an unrestricted Apple Silicon host with Emacs 32. Keep the current launch default until input, screen output, recovery and install checks pass. Then profile eight-surface queue latency, slow or unavailable services, viewer memory growth and shared CPU pressure. Run an extended soak with real agent workloads before changing admission policy. Do not infer GUI latency from the SVG transport samples.
