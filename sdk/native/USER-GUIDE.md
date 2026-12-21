# LispM Essential Applications — Gen 1 engineering preview

Launch `sdk/native/lispm desktop` after installing the supplied Essential projects
with `sdk/native/lispm install-essential Essential`. Choose an application from
the lambda menu. The Application Manager can launch other installed SDK apps.
Use Special > Shut Down to stop the session.

Finder starts in your macOS Home. Desktop, Documents and Downloads are
shortcuts to real directories. Go and Target take Home-relative paths such
as Documents/Projects. Previous and Next navigate long listings. Access
depends on macOS Files and Folders permissions for the launching application.
An access error keeps the prior location. Hidden paths, Library and symlink
traversal are restricted. Open the original directory directly. Finder Trash
uses private recovery storage in the current profile. Select an item there
and choose Restore. A conflicting file must first be moved to a different name.
Root-level folders are protected from Trash. Copy and move accept regular
files through 16 MiB on supported volumes. Finder-selected UTF-8 documents
up to 4096 characters can be saved to their original location. Other TextEdit
documents and Save copy remain in application support.
Application Manager uses the existing .lapp registry. Place user-selected
packages in Incoming under LISPM_APP_HOME before install/update.
Control Panels edits the next-session RMR admission credit setting.
Task Manager lists running applications and managed jobs. Cancel by task ID
or close an application by bundle ID.
System Information queries the current host. System Console displays session
application lifecycle events, not all system logs.

TextEdit supports small UTF-8 text documents (4,096 characters), with ESL
when Emacs is installed. Save before switching documents. Checkpoint manually;
crash recovery and Unicode editing need further validation.
Calculator is a local arithmetic expression evaluator, not a Lisp REPL.
Stickies stores private notes. Clock provides local time and stopwatch.
Character Map browses a bounded Unicode range. Help Viewer reads this guide.

## Distribution

Open arm64/Start Gen1.command on a logged-in Mac. It installs the included
bundles into ~/.lispm/freeze-preview and starts the SDK desktop. Only use
trusted code. Service grants do not sandbox native or Lisp processes.
Requires Python 3.9+, SBCL matching the compiled bundles, and Emacs for ESL.
The legacy Start Native Desktop.command starts the foundation separately.

## Open acceptance work

This checkpoint has limited application features. Finder runs bounded host
operations outside RMR. Settings include desktop preferences and credits.
Console coverage is limited to session lifecycle. Full app recovery, physical
input, long-running mixed workloads and stable API acceptance remain open.
Run python3 -IB sdk/native/gen1-test.py Essential from arm64 for a smoke test.
