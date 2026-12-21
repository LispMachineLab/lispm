#!/bin/sh
# SPDX-License-Identifier: AGPL-3.0-or-later
set -eu
cd "$(dirname "$0")/../.."
[ "$(uname -s)" = Darwin ] || { echo "macOS required"; exit 2; }
gui=0
want32=0
for flag in "$@"; do
  case "$flag" in
    --gui) gui=1 ;;
    --emacs32) want32=1 ;;
    *) echo "usage: sh runtime/lds/validate-macos.sh [--gui] [--emacs32]"; exit 2 ;;
  esac
done
export LISPM_EMACS=${LISPM_EMACS:-/Applications/Emacs.app/Contents/MacOS/Emacs}
export LISPM_DEPS=${LISPM_DEPS:-"$HOME/.lispm/user/elpa"}
export BROWSER_SRC=${BROWSER_SRC:-"$HOME/.lispm/sys/lispm-browser/lisp"}
export AUTH=${AUTH:-"$HOME/.lispm/user/lispm-auth-service/v0.2.8/darwin-arm64/lispm-auth-service"}
trial=$(mktemp -d /tmp/liv.XXXXXX)
trap 'rm -rf "$trial"' EXIT
mkdir "$trial/bin" "$trial/home"
export HOME="$trial/home" TMPDIR="$trial" LISPM_APP_HOME="$trial/apps"
unset LISPM_RMR_SOCKET LISPM_RMR_AUDIT LISPM_APP_CREDITS LISPM_DESKTOP_STATE EMACSLOADPATH
[ -x "$LISPM_EMACS" ] || { echo "Set LISPM_EMACS to an absolute executable path"; exit 2; }
printf '%s\n' '#!/bin/sh' 'exec "$LISPM_EMACS" "$@"' >"$trial/bin/emacs"
chmod 700 "$trial/bin/emacs"
export PATH="$trial/bin:$PATH" EMACS=emacs
# Some bundled libgccjit builds infer an invalid macOS 18 deployment target.
export MACOSX_DEPLOYMENT_TARGET=${MACOSX_DEPLOYMENT_TARGET:-14.0}
major=$(emacs -Q --batch --eval '(princ emacs-major-version)')
echo "Emacs $major on $(uname -m)"
if [ "$want32" = 1 ] && [ "$major" != 32 ]; then echo "Emacs 32 required"; exit 2; fi
failed=0
run() {
  name=$1
  shift
  echo "===== $name ====="
  if "$@"; then echo "PASS $name"
  else echo "INCOMPLETE $name (exit $?) — inspect errors above"; failed=1; fi
}
run bind python3 -IB - <<'PY'
import socket, tempfile, os
with tempfile.TemporaryDirectory() as d:
    denied = False
    for family, address in [(socket.AF_UNIX, d+"/probe"), (socket.AF_INET, ("127.0.0.1", 0))]:
        try:
            with socket.socket(family) as s:
                s.bind(address)
                s.listen(1)
                print(family.name, "listener created")
        except OSError as err:
            print(family.name, err)
            denied = True
    if denied:
        raise SystemExit(1)
PY
run focused sh runtime/iv/check-pre-native.sh
run applications sh runtime/lds/test_apps.sh
app_paths="$PWD/runtime/kernel/lisp:$PWD/sdk:$PWD/runtime/auth:$PWD/agent/lisp:$PWD/desktop/lisp:$PWD/builtin/finder:$PWD/builtin/stickies:$BROWSER_SRC:$(find "$LISPM_DEPS" -maxdepth 1 -type d |paste -sd : -):"
for suite in builtin/finder/test/lispm-finder-test.el builtin/stickies/test/lispm-stickies-test.el desktop/test/lispm-desktop-app-manager-test.el; do
  run "$suite" env EMACSLOADPATH="$app_paths" emacs -Q --batch -l "$suite" -f ert-run-tests-batch-and-exit
done
run session-batch python3 -IB runtime/lds/test_session.py
run session-filesystem python3 -IB runtime/lds/test_session.py --filesystem
run native-session-batch python3 -IB runtime/lds/test_session.py --native
run native-session-filesystem python3 -IB runtime/lds/test_session.py --native --filesystem
run app-timeout python3 -IB runtime/lds/test_app_timeout.py
run app-private python3 -IB runtime/lds/test_app_ipc.py
run app-filesystem python3 -IB runtime/lds/test_app_socket.py
run app-memory python3 -IB runtime/lds/app_memory.py
run kernel make -C runtime/kernel test-lisp
run editor make -C runtime/kernel test-emacs LISPM_AGENT=../../agent/lisp LISPM_UI=../../sdk LISPM_AUTH=../auth
for t in ipc/test_lifecycle ipc/test_ipc lds/test_lds desktop/test_desktop; do
  run "$t" python3 -B "runtime/$t.py"
done
run host-private python3 -IB runtime/lds/test_host.py
run host-filesystem python3 -IB runtime/lds/test_host.py --filesystem
run governance python3 -IB runtime/lds/test_budget.py
run credit-timeout python3 -IB runtime/lds/test_credit_timeout.py
run cold-desktop python3 -IB runtime/lds/test_cold.py
run native-adapter emacs -Q --batch -l runtime/lds/test_native_desktop.el -f ert-run-tests-batch-and-exit
run frame-model python3 -IB runtime/lds/test_frames.py
run retained python3 -IB runtime/lds/test_retained.py
export LISPM_KERNEL_PROGRAM="$PWD/runtime/kernel/build/lispm-kernel"
run mixed emacs -Q --batch -L runtime/kernel/lisp -l runtime/iv/mixed.el
run batch-pause python3 -IB runtime/lds/test_pause.py
if [ "${LISPM_SOAK:-0}" = 1 ]; then run soak python3 -IB runtime/lds/soak.py --seconds "${LISPM_SOAK_SECONDS:-90}"; fi
if [ "$gui" = 1 ]; then
  # Legacy retained diagnostic, not the production desktop acceptance.
  run headless-gui python3 -IB runtime/lds/test_headless.py
  run cold-gui python3 -IB runtime/lds/test_cold_gui.py
  run guide-gui sh runtime/iv/test_guide.sh --gui
  run graphical python3 -IB runtime/lds/test_graphical.py
else
  echo "Graphical suspension not requested. Use --gui in a logged-in graphical session."
fi
exit "$failed"
