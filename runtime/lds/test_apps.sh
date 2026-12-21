#!/bin/sh
# SPDX-License-Identifier: AGPL-3.0-or-later
set -eu
cd "$(dirname "$0")/../.."
tmp=$(mktemp -d /tmp/ivapps.XXXXXX)
trap 'rm -rf "$tmp"' EXIT
export HOME="$tmp" LISPM_APP_HOME="$tmp/profile" LISPM_IV_ROOT="$PWD" LISPM_IV_ROLE=applications
unset LISPM_LDS_ENDPOINT LISPM_RMR_SOCKET
export EMACSLOADPATH="$PWD/runtime/kernel/lisp:$PWD/sdk:$PWD/runtime/auth:$PWD/agent/lisp:$PWD/desktop/lisp:$PWD/builtin/finder:$PWD/builtin/stickies:$BROWSER_SRC:$(find "$LISPM_DEPS" -maxdepth 1 -type d |paste -sd : -):"
for app in runtime/launch/examples/*.lapp runtime/iv/Monitor.lapp; do
    python3 -IB runtime/launch/lapp.py install "$app" >/dev/null
done
emacs -Q --batch -l runtime/lds/app-host.el -l runtime/lds/test_system.el -l runtime/lds/test_apps.el
