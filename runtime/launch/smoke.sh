#!/bin/sh
# SPDX-License-Identifier: AGPL-3.0-or-later
set -eu
cd "$(dirname "$0")/../.."
: "${LISPM_DEPS:?Supply the local ELPA package directory}"
: "${BROWSER_SRC:?Supply the local lispm-browser/lisp path}"
trial=$(mktemp -d)
trap 'rm -rf "$trial"' EXIT
export HOME="$trial" LISPM_APP_HOME="$trial/app tests"
export EMACSLOADPATH="$PWD/runtime/kernel/lisp:$PWD/sdk:$PWD/runtime/auth:$PWD/agent/lisp:$PWD/desktop/lisp:$PWD/builtin/finder:$PWD/builtin/stickies:$BROWSER_SRC:$(find "$LISPM_DEPS" -maxdepth 1 -type d |paste -sd : -):"
unset LISPM_RMR_SOCKET LISPM_RMR_AUDIT LISPM_APP_CREDITS
for app in runtime/launch/examples/*.lapp; do
    python3 -I runtime/launch/lapp.py install "$app" >/dev/null
done
emacs -Q --batch -l runtime/kernel/test/desktop-smoke.el -l runtime/launch/smoke.el
