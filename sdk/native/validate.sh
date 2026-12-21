#!/bin/sh
# SPDX-License-Identifier: AGPL-3.0-or-later
set -eu
cd "$(dirname "$0")/../.."
unset LDS_TEST
tmp=$(mktemp -d)
trap 'rm -rf "$tmp"' EXIT
export LISPM_APP_HOME="$tmp/home"
cli="$PWD/sdk/native/lispm"
sbcl --noinform --no-sysinit --no-userinit --script sdk/native/macros.lisp
python3 -IB sdk/native/reliability.py
(cd "$tmp" && "$cli" new Example)
(cd "$tmp/Example"; "$cli" build; "$cli" package; "$cli" validate; "$cli" test)
"$cli" examples "$tmp/Examples"
for bundle in "$tmp"/Examples/*/build/*.lapp; do
    "$cli" install "$bundle" >/dev/null
done
set -- "${1:-test}" org.example.counter org.example.canvas org.example.monitor org.example.editor
mode=$1
shift
if [ "$mode" = gui ]; then
    echo "Check all five windows, mouse, Tab, resize, worker, Save and Special > Shut Down."
    "$cli" run --allow-worker "$@" || {
        code=$?
        if [ "$code" = 7 ]; then echo ENVIRONMENT-BLOCKED; fi
        exit "$code"
    }
else
    "$cli" test --allow-worker "$@"
fi
file="$LISPM_APP_HOME/Application Support/org.example.counter/Keep.txt"
echo preserved > "$file"
for key in "$@"; do "$cli" uninstall "$key" >/dev/null; done
grep -q preserved "$file"
echo "PASS install, launch, uninstall, retained application data"
"$cli" rollback org.example.counter
"$cli" test org.example.counter
"$cli" uninstall org.example.counter
grep -q preserved "$file"
echo "PASS rollback, relaunch, uninstall and retained data"
