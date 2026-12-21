#!/bin/sh
# SPDX-License-Identifier: AGPL-3.0-or-later
set -eu
cd "$(dirname "$0")/../.."
export LISPM_DEPS=${LISPM_DEPS:-"$HOME/.lispm/user/elpa"}
export BROWSER_SRC=${BROWSER_SRC:-"$HOME/.lispm/sys/lispm-browser/lisp"}
export AUTH=${AUTH:-"$HOME/.lispm/user/lispm-auth-service/v0.2.8/darwin-arm64/lispm-auth-service"}
gui=${LISPM_EMACS:-/Applications/Emacs.app/Contents/MacOS/Emacs}
if [ ! -x "$gui" ]; then gui=$(command -v emacs); fi
trial=$(mktemp -d)
trap 'rm -rf "$trial"' EXIT
export HOME="$trial" LISPM_APP_HOME="$trial/apps" TMPDIR="$trial"
export EMACSLOADPATH="$PWD/runtime/kernel/lisp:$PWD/sdk:$PWD/runtime/auth:$PWD/agent/lisp:$PWD/desktop/lisp:$PWD/builtin/finder:$PWD/builtin/stickies:$BROWSER_SRC:$(find "$LISPM_DEPS" -maxdepth 1 -type d | paste -sd : -):"
unset LISPM_RMR_SOCKET LISPM_RMR_AUDIT LISPM_DESKTOP_STATE LISPM_LDS_ENDPOINT
case "${1:-}" in
  --gui)
    python3 -IB - "$gui" "$PWD/runtime/iv/test_guide_gui.el" <<'PY'
import subprocess, sys
proc = subprocess.run([sys.argv[1], "-Q", "--no-splash", "--load", sys.argv[2]], timeout=30)
if proc.returncode:
    print("NS guide GUI probe exit", proc.returncode, file=sys.stderr)
    sys.exit(1)
PY
    ;;
  "")
    "$gui" -Q --batch --eval '(setq native-comp-enable-subr-trampolines nil)' -l lispm-desktop -l runtime/iv/test_guide.el -f ert-run-tests-batch-and-exit
    "$gui" -Q --batch --eval '(setq native-comp-enable-subr-trampolines nil)' -l desktop/test/lispm-desktop-test.el --eval '(ert-run-tests-batch-and-exit "lispm-desktop-test-guide")'
    ;;
  *) echo "usage: sh runtime/iv/test_guide.sh [--gui]" >&2; exit 2 ;;
esac
