#!/bin/sh
# SPDX-License-Identifier: AGPL-3.0-or-later
set -eu
cd "$(dirname "$0")/../.."
trial=$(mktemp -d)
trap 'rm -rf "$trial"' EXIT
export LISPM_DEPS=${LISPM_DEPS:-"$HOME/.lispm/user/elpa"}
export BROWSER_SRC=${BROWSER_SRC:-"$HOME/.lispm/sys/lispm-browser/lisp"}
export AUTH=${AUTH:-"$HOME/.lispm/user/lispm-auth-service/v0.2.8/darwin-arm64/lispm-auth-service"}
export HOME="$trial" LISPM_APP_HOME="$trial/apps" LISPM_IV_ROOT="$PWD"
unset LISPM_RMR_SOCKET LISPM_RMR_AUDIT LISPM_APP_CREDITS LISPM_DESKTOP_STATE
LISPM_LDS=retained sh "Start LispM.command" --check
sh runtime/iv/test_guide.sh
make -C runtime/kernel all compile test-rmr test-native-rmr
sh runtime/iv/build.sh
runtime/iv/Monitor.lapp/Contents/Monitor --probe
python3 -IB runtime/ipc/test_private.py
for t in iv/test_router iv/test_channels iv/test_session launch/test_launch; do
    python3 -B "runtime/$t.py"
done
emacs -Q --batch -L runtime/kernel/lisp -l runtime/iv/test_integration.el -f ert-run-tests-batch-and-exit
sh runtime/launch/smoke.sh
