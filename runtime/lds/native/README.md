# LispM Native Foundation • validation candidate

Base 39ce227c3f924c315880e867effcdce3f3fbfd4b. No default switch,
architecture freeze, public release, Developer ID signature or notarization.

## Private installation and rollback

Use Apple Silicon, Python 3.9 or later and SBCL. Keep the original unpacked
distribution for matching uninstall. From NativeFoundation-arm64 run

    mkdir -p "$HOME/Applications"
    python3 -IB install.py install "$HOME/Applications/LispM-Native-Review"
    sh "$HOME/Applications/LispM-Native-Review/Start Native Desktop.command"

Use Special > Shut Down before removal. From the same unpacked distribution

    python3 -IB install.py uninstall "$HOME/Applications/LispM-Native-Review"

The installer refuses existing destinations. Uninstall stops on altered,
extra or missing files. Finder metadata can therefore require manual review.
The existing source launcher and other installations are untouched.
Native preferences remain under ~/Library/Application Support/LispM/NativeFoundation.
Pass --reset-native to the validation launcher for a new profile with the
old JSON retained. To set a picture use

    sh "Start Native Desktop.command" --picture "$HOME/Pictures/Desk.png" fit
    sh "Start Native Desktop.command" --no-picture

JPEG or PNG up to 32 MiB. Options fill, fit, center and tile. Missing files
fall back to the desktop colour. Pictures are referenced, never copied.

From the outer delivery directory restore the Git bundle with its original
shallow boundary. Plain git clone loses that boundary.

    sh restore.sh restored
    git -C restored switch --detach 39ce227c3f924c315880e867effcdce3f3fbfd4b
    git -C restored switch work/native-foundation

## Reproduction in the source root

Xcode command line tools and Homebrew SBCL are required for source builds.

    make -C runtime/kernel all
    sh runtime/lds/native/verify.sh
    python3 -IB runtime/lds/native/package.py ../New-Native-Distribution
    sh runtime/lds/native/validate.sh

The final command opens a real graphical session from source after tests.
It runs optional Elisp comparisons and ESL only when Emacs is available.
Exit 7 from the native launcher means no WindowServer window was obtained.
A zero exit status alone cannot certify GUI behaviour.

Run each duration separately, in ascending order. These use disposable
profiles, terminate their own desktop owner and alternate icon selection
with RMR echoes. No physical input, compiler, language server or AI workload
is exercised. Collect the output outside the installation directory.

    for duration in 90 3600 21600 86400; do
      python3 -IB runtime/lds/native/endurance.py "$duration" >"soak-$duration.log" 2>&1 || break
    done

For each checkout run python3 -IB runtime/lds/native/bench.py. For the
private IPC echo comparison run python3 -IB runtime/lds/native/bench-rmr.py
with an absolute path to each checkout, after building both kernels.

## Acceptance procedure

Use a disposable macOS graphical account. Compare original and candidate
at the same point dimensions, locale and backing scale. Capture each
window with Shift-Command-4 then Space. Record physical input and screenshots
separately from the harness. Check lambda > About LispM, keyboard dismissal,
focus, right click, Home and Trash selection, drag and snap, Ctrl-Option-B/F,
View > Arrange Icons, workspace create/select/close, resize between displays,
minimize/restore, loss of focus while pressing, Special > Shut Down and relaunch.
Verify placement and workspace restore without the open menu. Exercise
Thai IME and paste when a text target is implemented. Record absent features
as failures. Repeat with Emacs absent from PATH. No shell fallback is used.

## Ownership and migration map

| Original or shared source | Current implementation and limits |
|---|---|
| sdk/lispm-ui-controls.el, lispm-ui-layout.el | appkit.lisp owns press capture, bevel colours, geometry and grid navigation |
| sdk/lispm-ui-draw.el, lispm-ui-menu.el, lispm-ui-modal.el | draw.lisp owns rectangle edges, labels, menu rows, enabled rules, checking and cycling. Nodes use surface coordinates and parent clipping for hit tests |
| sdk/lispm-ui-alert.el | surface.lisp uses the single default button case. Full button combinations, metrics and alert artwork remain incomplete |
| desktop/lisp/lispm-desktop-surface.el | desktop.lisp ports edge anchoring, free cells, rows and snap. surface.lisp owns drop, step, drag, picture positioning, icon shading and selection |
| desktop/lisp/lispm-desktop-platinum-menubar.el | surface.lisp ports bar stripes, corners, workspace selection and menu commands. Eight stable workspace identities retain independent icon positions. Lambda uses the text fallback |
| desktop/icons/os9 | assets.py compiles original hard-disk and trash SVG rectangles. Finder-dependent opening is unavailable |
| runtime/lds/lds.py, frames.py, scene.py | Existing LDS scene leases and logical desktop/dialog frames. One main native window and a subordinate dialog. No general cross-process window control |
| bridge.m | NSView receives events and draws primitives. NSWindow hosts surfaces. Native event serial, generation and shared monotonic clock fence stale releases. No native GUI widgets |
| desktop_runtime.py, retained.py | Existing broker, RMR and retained lifecycle. Restart limit of three owner replacements per minute. Reconstruct state and discard capture after failure. No mutation retry |
| profile_store.py | Version 1, single writer, validation, temporary file, fsync and atomic rename. SBCL owns committed positions and workspace layouts and identities. Profile stores window dimensions and picture choice. No menu, capture, focus or command is persisted |
| runtime/lds/esl | Optional capability-bound document backend on inherited IPC. A trusted caller selects an existing document. The remote save request cannot choose a destination. Crash reopen requires a fresh grant. Unsaved recovery copies need explicit handling |
| runtime/kernel, runtime/ipc | Existing scheduler and private broker retained. No hard OS CPU/RAM caps claimed |

## Known gaps and dependencies

The active package uses an explicit file list. Legacy apps including Finder,
TextEdit, and their test launchers remain outside it. The original .lapp
loader and management source remain in Git. Full application management is
not exposed through this native session. The source launcher is unchanged.

Do not accept full UX parity yet. Missing or partial areas include the
remaining control strip modules and status artwork, exact font measurement, dialog
styles, full menu tracking, arbitrary SVG operations, native text input,
IME, clipboard, native window placement validation and full independent workspace
contents. Display recovery is exercised separately from broker or bridge
failure. There is no verified physical GUI comparison or all-day resource
audit. The private channel does not prove filesystem socket behaviour.

Preserve AGPL-3.0-or-later source notices, attribution, original assets,
build scripts and matching source when distributing. SBCL COPYING and
CREDITS accompany the saved kernel. Python, SBCL command line, macOS
frameworks and optional GNU Emacs are external prerequisites. The runtime
does not bundle GNU Emacs. Full transitive licence clearance and signing
remain unverified. See the delivery acceptance report for measured results.

## Engineering candidate update

Use LispM.app from its installed directory for Finder startup.
It execs the adjacent launcher. Keep the entire directory together. This is
a local build with no Developer ID or notarization. Do not disable Gatekeeper.
For diagnostics use the shell launcher above. Quit the review session before
switching builds. Copy the profile directory before first launch. Older builds
do not preserve additional workspace records on write.

From the distribution folder run

    sh "Validate Native Foundation.command"
    sh "Validate Native Foundation.command" --gui
    sh "Validate Native Foundation.command" --soak 90s

The other durations are 1h, 6h and 24h. Reports go to a fresh directory
printed under HOME. Exit 2 means a blocked gate 1 means a failure and 3 indicates incomplete acceptance.
The filesystem check is a listener probe. Use sh runtime/lds/native/validate.sh
from the source root for the project integration suites. The GUI check uses
a disposable profile. Close each window to continue. Physical behavior needs
manual inspection even if the program exits normally. For the optional
single-line probe use a disposable clipboard, compose Thai and accented
characters, click to move the caret and exercise Command-A/C/X/V. Check the
candidate box location and change focus mid-composition. The probe replaces
clipboard contents on copy or cut. It admits one edit at a time and up to 256
UTF-16 units. It has no document save path. It uses an optional batch ESL
session and no native text widget. It is excluded from normal startup.

## Transport and ownership

The drawing pipe uses a four-byte unsigned network-order body length followed
by JSON [generation, desktop operations, optional dialog operations, serial].
The cap is 2 MiB and each group permits at most 32768 operations.
The native reader has a partial-read deadline and gates on generation,
geometry and serial. Python drains in 32 KiB chunks under a two-second
deadline. SBCL scene lines have a 2 MiB reader limit. The scene must also
fit 2 MiB JSON, 112000 packed base64 bytes and the IPC v1 131072-byte line.
Complex incompressible scenes can hit the packed limit first.
Three small decoded drawings may be reused after LDS has validated state.
No command or input acknowledgement is cached. A failed bridge process
(signal or pipe status 9) may restart three times in sixty seconds. Protocol
errors stop the session. WindowServer failure exits 7. The supervisor resets
serials and discards capture on reconnect. The in-process broker shares the
supervisor fault domain.

The SBCL owner controls workspace identity and icon offsets. Switching
preserves other layouts. Closing drops that layout only and selects its
neighbor. The production child is modal. Logical families support display.workspace moves in LDS. The physical cross-window adapter is incomplete.
The profile retains the main window origin in global screen points. A missing
display falls back to centering. Native placement still needs physical tests.
The old profile's active offsets migrate into its active workspace. Inactive
workspaces start with automatic layout. Unknown schema versions are refused.


## Closure validation

The bundled executable is LispM.app/Contents/MacOS/LispM. Its first entry
execs the supervisor through the shell script without a terminal. The same
executable runs with --desktop as the NSView presenter. A preflight requires
an active display, then checks the actual WindowServer window number.
The source-only offscreen harness is separate. Main desktop startup does
not start ESL. Validation deliberately starts it if Emacs is installed.

The Control Strip reuses the Platinum tab artwork and has a clock, collapse
and status menu. Drag across menu titles, use arrows, scroll or press Escape.
Check icon placement before and after closing a workspace. LDS moves children
with their parent, retains focus per workspace and rehomes removed workspace
members to the selected workspace when the desktop supplies its live IDs.
The independent test client exercises these logical operations, not physical
cross-process windows. Snapshot restore validates into a detached Display.
Only after validation is the replacement published.

The mixed test compiles appkit.lisp externally in SBCL, submits concurrent
RMR wait jobs, exercises a dialog, changes workspaces, checks the profile,
tests optional ESL documents and restarts LDS. Keep both the report directory
and REVISION. Exit status 3 means unresolved review, 2 environmental blocks
and 1 a failed check. No automatic freeze or default change is performed.


## Native window and input validation

Run sh "Validate Native Foundation.command" --gui in the unpacked folder.
The offscreen test creates a desktop and two NSWindows, then injects NSEvents.
The physical test is separate. After checking the first desktop, use Special
> Shut Down. A second desktop opens. Click the center of each test control,
move and resize the windows, test minimize and restore, close both and shut
down again. Test composition, Thai, candidate location, dead keys, selection,
copy, cut and paste in the optional ESL probe. Manual copy/cut replaces the
system clipboard. The automated pasteboard check uses a unique private board.
A missing display or unavailable pasteboard does not count as success.

An alphanumeric frames-apps surface and a retained scene of the same ID are
required for the presenter. Each surface incarnation gets a distinct token
until destruction. Geometry is expressed in screen points, drawing and mouse
coordinates in scene units. LDS publishes owner-directed events on lds.input.
Applications must check both the target and incarnation. Closing is a request.
The owner handles unsaved state before destroying its surface. The internal
fixture uses disposable documents only. Restore owners and their retained
scenes after LDS loss before accepting input. Full automatic reconstruction
of third-party processes is outside this test.

## Whole session measurement

session_usage.py visits the supervised descendant tree via macOS libproc.
Each row distinguishes summed RSS from summed per-process physical footprint.
Neither is system-wide unique RAM. Sampling misses short-lived processes
between samples. No WindowServer-wide memory is attributed. The idle sample
includes the bridge and excludes the optional ESL probe. The two-window
sample adds two SBCL owners. The long mixed workload is a separate service
test. Its CPU estimate includes stable PID/start pairs only.

For an uninterrupted check from Terminal, keep the Mac plugged in, lid open
and run from the distribution folder

    /usr/bin/caffeinate -i sh "Validate Native Foundation.command" --soak 24h

Use 1h or 6h for the corresponding shorter runs. The printed directory
contains service.log, report.json, REVISION and resources.json on completion.
An interrupted run remains UNVERIFIED. Do not concatenate separate runs.
A successful workload is not an architecture acceptance. A nonzero runner
exit is expected when review is incomplete or other gates are blocked.
