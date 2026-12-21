# Spatial workstation development checkpoint

Use REVISION for the exact source hash. The freeze baseline is e51328c.
On macOS arm64 open arm64/Start Gen1.command. For live review use
arm64/Review Platinum.command instead. Both use ~/.lispm/freeze-preview.
They require Python 3.9+, matching SBCL 2.6.11 and optional Emacs for ESL.
Use trusted apps only. The supervisor is not an OS sandbox.

## Interaction and persistence

Double-click Home or Trash for Finder. The Window menu derives its entries
from LDS across workspaces. Control-Tab opens it, arrows select, Return
activates, Escape dismisses. Clicking the background returns to Desktop.
Use the active app title for its command, shade, zoom, minimize and close.
Control Panels > Desktop selects a tint, placement memory and title double
click behavior. Apply writes Preferences/desktop-v1.json atomically with
a checked revision. Preferences/placement-v1.json holds main-window geometry
by application ID, saved at graceful shutdown. Sizes are bounded on restore.
DesktopProfile/desktop.json retains workspaces, icon positions and strip state.
The previous profile remains separate. For rollback quit via Special and run
the previous e51328c package, or clone history.git and check out e51328c.
Do not delete the new profile if it contains documents you want to keep.

## Verification

Run python3 -IB sdk/native/gen1-test.py Essential from arm64 for integration.
Run python3 -IB sdk/native/mixed.py Essential 15m for the mixed service and
logical window exercise. Other durations are smoke, 1h, 6h and 24h.
The script uses temporary storage. Clipboard reads do not get logged.
It measures focus to encoded frame, not physical input to display.
See the delivery evidence for actual run duration and gate results.

## Remaining requirements

The full owner directive remains open. Current implementation has one
app-specific command per window, basic menus and bounded UTF-8 editing.
The caret uses fixed cell widths and code points. Complex scripts, full IME,
accessible native semantics, multi-selection, arbitrary desktop objects,
volume mounting, complete drag and drop, association picker, multi-window
document workflow, full menu coverage, all control-strip modules and desktop
preferences, Gallery, external SDK validation and performance gates need work.
Finder uses bounded service operations outside RMR. Session close guards cover
TextEdit and Stickies over the normal close paths. Forced termination or
concurrent edits can lose work. Save important edits before exiting.
The SDK is not frozen. Physical visual approval remains with the owner.
