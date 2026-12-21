# RMR IV application architecture and installation

Independent review build, 16 December 2026. Native acceptance is pending. This report and Application-Tests.md supersede the application status of RMR-IV-Closure.md. Emacs 32 is deferred.

Input LispM-RMR-IV-Complete-source(1).zip matched the locally archived Complete tree byte for byte. SHA-256 871a30b85a9f2557e311318e0ea92c38246926d357a735e0a22bce3a63858299. The Git bundle preserves work/lds-independent, iv-app-base at 4bc9c5a6a7fb76a242a6dc07169b3d98e7a09900 and rmr-iv-app-review. The installed runtime/launch/release/REVISION identifies the build. Existing license files and distribution notes in RMR-IV-Closure.md still apply.

## Start and roll back

Use a logged-in Apple Silicon Mac, Python 3.9+, SBCL on PATH, graphical GNU Emacs with SVG and the usual LispM package cache. For source builds use Xcode tools. Back up ~/.lispm and your existing Emacs profile including stickies.org. Quit the prior version. Never share a live profile between installations. Extract LispM-RMR-IV-Applications-arm64.zip and run from LispM-IV.

~~~sh
shasum -a 256 -c runtime/launch/release/SHA256SUMS
sh install-phase4.sh "$HOME/Applications/LispM-IV-Applications"
cd "$HOME/Applications/LispM-IV-Applications"
LISPM_LDS=retained sh "Start LispM.command"
~~~

The single launcher keeps the original experience by default. Request retained mode explicitly for the shared host. A failure to create the initial IPC service falls back to the original session. In the viewer use C-c f for Finder, C-c n for the next projection, M-x iv-application-open for a catalog ID or org.lispm.stickies or org.lispm.chooser, M-x iv-applications for current instances and M-x iv-application-close to request a close. The primary can use the same commands or original registered .lapp and Stickies activation paths. Install trusted bundles through M-x lispm-lapp-manage. Quit applications before updating or uninstalling their bundles. Catalog propagation can take several seconds. No sample is installed automatically.

Save modified documents, quit the primary normally, and answer any remaining save prompts. A peer with unsaved work may stay open. For compatibility mode run sh "Start LispM.command" without LISPM_LDS. For rollback quit both peers, run sh runtime/lds/uninstall.sh from the new installation, then launch the untouched preceding installation. The uninstaller verifies tracked files and quarantines the tree. Preserve additional user-created files from that tree separately. It does not roll back profile data. Restore backups only if needed.

## Ownership and boundaries

The retained launcher starts its broker, worker kernel, LDS and desktop service before spawning the shared GNU Emacs runtime, editor and viewer. The launcher retains session lifetime control. Ending the primary intentionally ends the session. Suspension is supported. A surviving runtime after deliberate session shutdown is not a standalone login environment.

| Application or operation | Owner with retained mode | Primary dependence and test boundary |
|---|---|---|
| Finder navigation and installed bundle activation | Viewer with original Finder, directory hook, host handoff | Batch navigation verified. Primary still handles its own Finder windows and editing. External bundle installation remains in original Finder |
| Stickies | Shared Elisp, original note store and graphical AppKit adapter | Batch save, quit and recovery verified. Native chrome, menu focus and placement pending. Avoid opening the same store from another Emacs |
| File chooser | Shared original LispM UI dialog for explicit chooser operation | Directory model tested. Dialog interactions pending. Synchronous editor callbacks stay local. Open-with still requires a declared extension |
| Local Notes, Elisp | Shared host, attached file buffer | Open and close verified. Unsaved edits cannot be reconstructed after forced death |
| Match Counter, hybrid | Shared host plus RMR search | Real matching result and close verified |
| Time Stamp, SBCL | Existing exec worker and independent sbcl --script | Timestamp and normal termination verified |
| RMR Monitor, native | Existing exec worker and native process | Probe verified. Interactive window pending |
| Launcher, status, desktop operations | Catalog and activation through Unified IPC. SBCL owns desktop/window state. Viewer owns retained display | Primary independent for supported actions. Original menu construction, settings and arbitrary M-x commands still need their owning Emacs |
| Editor, terminal, browser, console, agent board, guide, characters | Existing desktop and editor adapters | Primary for editor buffers, insertion context, modes, browser tabs and session UI |
| Chat, ERC, Slack, Telega, EMMS, games, Yeetube | Existing optional packages and integrations | Preserved in primary. No migration of their connection state, credentials, playback or package-specific hooks |
| App Manager, installer, store, skins and global settings | Existing desktop | Inventory tests verified. Global configuration and system menu parity remain primary-dependent |

The source contains two built-in directories and four schema-1 manifests. Optional packages are compatibility paths. They were not all run. Application frames use their original Emacs and AppKit presentation. LDS retains desktop/Finder projections, not arbitrary editable application buffers. The new peer catalog does not turn a logical window into an independently rendered application surface.

## Interface frozen for review

The adapter uses Unified IPC v1 service org.lispm.applications. Open and close use methods open and close with id and optional args array. List uses list with an empty object, returning running and installed ID arrays. Up to 32 string arguments and 8192 encoded argument characters. One outstanding forwarded handoff. Acknowledgement accepted means handed to the event loop. It does not imply authorization, successful launch or completion. Query list again and inspect application results. Timed-out mutations have unknown outcomes. No automatic replay. Runtime selection stays in Info.json and the existing prepare, prompt and digest recheck. No code or executable paths are sent as IPC methods.

Host IPC is an adapter on the existing link, not another socket listener. App snapshots reconcile the desktop service's iv-host records. The two display peers request catalog state asynchronously at most once per two seconds when active. The shared Emacs owns its buffers and app frames. Execution uses a lazy kernel with the existing application owner IDs, task cancellation and supervisor. Its admission role may take slots 3–7 only. This is dispatch coordination, not an RSS cap. A cooperative Elisp handler can still stall its fellow hosted apps. Trusted bundles run with the user's privileges. Private same-user IPC does not sandbox them. Stop all instances before mutating a bundle, especially Elisp code without a native guard.

The same launcher restart helper limits abnormal exits to three retries per rolling minute per peer. Session snapshots restore display state. Stickies reads saved notes on a fresh open. Bundle entry points are never restored as commands. A deliberate host exit is not a crash. Relaunch the session if needed. During broker loss app buffers remain local. Prior handoffs are discarded. Confirm state before retrying. Pending work still includes native focus and menu parity, delayed state after abnormal exit, blocked filesystem cases and long-duration resource checks.

## Launcher hotfix

The original application review package invoked launch.py with Python isolated mode. That
mode omits the script directory from the module search path, so importing budget failed
before startup. The launcher now explicitly resolves its own LDS and sibling IPC module
directories. Isolated mode remains enabled.

The installer now runs the actual retained entry point with an import-only check before
accepting the new installation.

~~~sh
LISPM_LDS=retained sh "Start LispM.command" --check
LISPM_LDS=retained sh "Start LispM.command"
~~~

The first command must print LDS launcher imports OK. It does not test listener
availability or graphical rendering. Install the fixed ARM64 ZIP into a fresh destination
such as ~/Applications/LispM-IV-Applications-LauncherFix. Keep the earlier installation
for rollback. The hotfix changes no application, scheduler or display interfaces.

## macOS NS Guide crash workaround

A user crash report from GNU Emacs 31.1 on macOS 27.3 showed a fatal
invalid memory access in face_for_font/face_for_char while executing
window_text_pixel_size, called under seq-map-indexed from a timer.
The guide's eager tall-step measurement is the matching source path.
The report does not establish the precise native Emacs defect.

On the NS backend the guide now skips eager pixel measurement in both
fit and render. It uses a conservative height (480 pixels, reduced on
small parent frames), normal wrapping and existing controls. Other
backends retain the original measurement. Text, menus, desktop, app
hosting, RMR and IPC are unchanged. The guide's buttons may sit closer
to its content rather than flush with the bottom. Native verification
is required before claiming the crash is resolved.

Install the fixed GuideFix ARM64 package to a separate location. To
run the focused native guide probe from the source tree, use

~~~sh
sh runtime/iv/test_guide.sh --gui
~~~

It opens and closes a disposable graphical guide with every available
step and exits. This is also included in the unified --gui validator.
