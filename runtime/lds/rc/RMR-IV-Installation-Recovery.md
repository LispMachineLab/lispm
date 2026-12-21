# Install and recovery
Extract the arm64 archive on Apple Silicon. Python 3.9+, SBCL, supported graphical GNU Emacs 31.1, SVG and existing LispM cached dependencies required. Use a fresh destination; back up ~/.lispm and unsaved files. Do not run two versions sharing a profile.

```sh
shasum -a 256 -c runtime/launch/release/SHA256SUMS
sh install-phase4.sh "$HOME/Applications/LispM-IV-RC"
cd "$HOME/Applications/LispM-IV-RC"
sh "Start LispM.command"
```

Default is original compatibility mode, explicitly announced. To test retained independent mode:
```sh
LISPM_LDS=retained sh "Start LispM.command" --check
LISPM_LDS=retained sh "Start LispM.command"
```
An initialization failure now exits nonzero and prints instructions for explicit compatibility mode (LISPM_LDS=0). No silent fallback. The retained Launcher prints the private session root. Use M-x iv-editor-open (reopen), iv-session-status, iv-system-shutdown in viewer/editor, iv-app-manager for experimental shared Apps panel. C-c f opens Finder; C-c n cycles projected surfaces. From a second terminal:
```sh
python3 -IB runtime/lds/session_control.py /tmp/lds-REPLACE status
python3 -IB runtime/lds/session_control.py /tmp/lds-REPLACE editor.open
python3 -IB runtime/lds/session_control.py /tmp/lds-REPLACE shutdown
```
If broker is down, send SIGTERM to the verified launcher PID only (never killall). It requests cooperative shutdown; if an owner is suspended resume it and answer its save prompts. Do not SIGKILL a document owner or launcher when unsaved changes exist. A declined prompt retains the session. On crash consult Emacs autosave, Stickies saved notes and app data; no command replay.

Rollback: shut down current session and confirm processes exited; run previous installed Start LispM.command. Optionally run sh runtime/lds/uninstall.sh from RC installation; it verifies release integrity and moves installation to a private sibling backup. Keep user data and old installation. No data-schema downgrade promised.

Native full validation from the source tree with Git and dependencies:
```sh
sh runtime/lds/validate-macos.sh --gui
LISPM_SOAK=1 LISPM_SOAK_SECONDS=3600 sh runtime/lds/validate-macos.sh --gui
```
Replace 3600 by 90, 21600, 86400. Tests run fresh profiles; do not signal production PIDs. Emacs 32 deferred. Manual native acceptance: actual keyboard/mouse, window moves/resize/focus, menus, app authorization, save refusal with actual modified file, settings/App Manager, Finder, shutdown/reopen, and cold restart.
