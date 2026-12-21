# Original desktop preservation

Baseline fc3baf7c43d7a8d990cfd6c4f59a3defa3fbcf69. Upstream reference 0c11a3a5ce3f2e6dd565304c4606b0e41c8c5614. The user explicitly superseded the retained-viewer UX and requested native original integration as the default. Compiler warnings were excluded. The change does not alter upstream desktop rendering, assets, AppKit, Finder, menus or window hooks. The previous IV bundle/Guide fixes remain.

## Launch
```sh
sh "Start LispM.command"
```
The supervisor starts the SBCL worker/broker, LDS, existing desktop service and shared app host, then runs the actual upstream desktop init directory in an independent Emacs process. The primary editor is absent by default; `M-x iv-editor-open` launches the optional separate editor with a plain GNU Emacs profile. The upstream Emacs icon and integrated editor windows/workspaces remain available in the desktop runtime to preserve their established interactions. Closing the separate primary editor does not close the desktop. `M-x iv-session-status` reports desktop, applications and editor PIDs. The original Shut Down command requests cooperative session shutdown; original save prompts run in the document owners. A declined shutdown leaves the supervisor running. `LISPM_LDS=retained` is a historical launch alias for the same original desktop; the old retained viewer remains a diagnostic fixture only. Explicit recovery `LISPM_LDS=compat sh "Start LispM.command"` does not start the supervised LDS/IPC session. There is no silent fallback.

## Ownership and trade-offs
- The original desktop runtime owns live desktop pixels, gestures, icons, menus, Finder, original application windows and integrated editor. Its renderer sizes against the real content viewport rather than the fixed 1024x720 cold render. The original native frame chrome and AppKit remain in place. Native display operation continues locally if IPC is disconnected. Neither a primary-editor process nor a batch scene exporter is required for startup.
- The existing LDS native frame registry (frames-viewer namespace retained for compatibility) receives snapshots of actual desktop frames and reconciles them after reconnection. The primary uses frames-primary. Existing revision/expiry fences apply. Native input, styling, resize and focus events use the host OS and original Elisp; LDS controls logical geometry through the native adapter. There is no cross-process physical WindowServer guarantee. Retained scene/display services and old regression fixtures remain available, but the native host does not start the cold SVG exporter or its settings watcher.
- The desktop's original settings, app menu and app loader remain local, preserving commands, prompts and return values. Explicit shared host commands (iv-application-open, iv-application-close, iv-system-settings, iv-app-manager) remain available. Do not open duplicate instances of the same stateful application in two runtimes. Full single-writer settings and automatic shared app routing are unresolved; some non-editor operations share the desktop Emacs event loop as before. This is a deliberate UX-preserving boundary, not evidence of full runtime/fault separation for all apps.
- The session supervisor owns process lifecycle and restarts with a bounded policy. Desktop crash recovery reconstructs the original desktop from its normal persisted state, not stale retained commands. Unsaved desktop-runtime buffers cannot be recovered after an abrupt crash. Separate editor startup and its user extension configuration are not a replacement for the integrated editor.

## Evidence
| Gate | Result | Evidence |
|---|---|---|
| Native peer adapter | PASS batch | 2/2 ERT, no viewer loaded, original buffer untouched, shutdown delegation |
| RMR | PASS | 14/14 ERT, 20/20 native |
| LDS frame model | PASS private | Three-owner focus, resize once, stale rejection after recovery |
| Lifecycle | PASS batch | Legacy and native desktop role, cooperative refusal, editor death and reopen, app host restart, shutdown; real standalone application fixture operations |
| Default launcher import | PASS | sh Start LispM.command --check |
| Real filesystem session | ENVIRONMENT-BLOCKED | AF_UNIX bind EPERM before desktop launch |
| GUI comparison | ENVIRONMENT-BLOCKED | Actual Emacs.app launches against disposable upstream and baseline plus adapter both exited -6 before observed presentation. No screenshot exists. |
| Desktop UX and independence | UNVERIFIED | Original implementation is the active launch route; full native resize/scaling, original interactions, 60-second graphical pause, menus, and save prompts require actual visual acceptance |
| Stable / Architecture freeze | NOT APPROVED | Native acceptance incomplete |

Raw logs are adjacent. No service or socketpair test is counted as graphical presentation or filesystem integration.

## Native acceptance
Use the installed package in a disposable copy. Obtain upstream source at reference revision, or use a checkout of that revision. Run the interactive script with the two copies and a results directory:
```sh
sh runtime/lds/validate-original-desktop.sh /absolute/path/to/disposable-upstream /absolute/path/to/results
```
This launches both real desktops sequentially, uses separate disposable homes, captures two screenshots at different window sizes per run with screencapture, and collects actual manual interaction observations. Preserve default look, display scaling, resolution and equivalent window geometry. It requires a logged-in Mac, sufficient permissions for screenshot capture and the original first-run dependencies/authentication. Inspect output images side-by-side; neither creation of an image nor the script's exit alone constitutes a pass. Repeat launch with no primary, start primary, suspend only the confirmed editor PID for 60s and verify actual Finder and original desktop operations, then resume/close/reopen primary. Use disposable documents only. Run the existing full validation suite separately with `sh runtime/lds/validate-macos.sh --gui` (legacy retained graphical cases are diagnostics). No compiler fixes, new toolkit or RMR V changes.
