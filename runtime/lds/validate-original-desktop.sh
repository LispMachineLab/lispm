#!/bin/sh
# SPDX-License-Identifier: AGPL-3.0-or-later
# Interactive, logged-in macOS acceptance. Both source directories must be
# disposable copies; original init writes settings/first-run markers there.
set -eu
root=$(CDPATH= cd "$(dirname "$0")/../.." && pwd -P)
[ "$#" -eq 2 ] || { echo "usage: sh runtime/lds/validate-original-desktop.sh /path/to/disposable-upstream-copy /path/to/results"; exit 2; }
upstream=$(CDPATH= cd "$1" && pwd -P)
[ "$upstream" != "$root" ] && [ -f "$upstream/desktop/init.el" ] || exit 2
mkdir -p "$2"
results=$(CDPATH= cd "$2" && pwd -P)
[ "$(uname -s)" = Darwin ] || exit 2
gui=${LISPM_EMACS:-/Applications/Emacs.app/Contents/MacOS/Emacs}
[ -x "$gui" ] || exit 2
trial=$(mktemp -d /tmp/ivux.XXXXXX)
echo "Using disposable home $trial and the two source copies. No existing user profile is loaded."
echo "Keep the same look, display scale, screen and window sizes for both runs."
for phase in upstream integrated; do
    mkdir -p "$trial/$phase/home"
    export HOME="$trial/$phase/home" LISPM_APP_HOME="$trial/$phase/home/apps"
    unset LISPM_LDS_ENDPOINT LISPM_IV_POOL LISPM_SERVICE_DESKTOP LISPM_RMR_SOCKET EMACSLOADPATH
    export LISPM_EMACS="$gui" LISPM_EDITOR=manual LISPM_LDS=native
    if [ "$phase" = upstream ]; then
        "$gui" --init-directory "$upstream/desktop" >"$results/$phase.log" 2>&1 &
    else
        sh "$root/Start LispM.command" >"$results/$phase.log" 2>&1 &
    fi
    child=$!
    echo "[$phase] Complete original startup/authentication. Resize to a common size."
    echo "Verify menus, Finder, icon selection/double click, drag/context menus, launch and close application."
    echo "Press Return once ready for interactive window capture. If startup fails, enter fail."
    read -r answer
    if [ "$answer" = fail ] || ! kill -0 "$child" 2>/dev/null; then
        echo "$phase FAILED or environment-blocked; inspect log" | tee -a "$results/observations.txt"
        echo "Stop any remaining disposable processes using their normal Quit action. PID $child"
        exit 1
    fi
    /usr/sbin/screencapture -i "$results/$phase.png"
    echo "Resize again, exercise Finder keyboard navigation and desktop context menus, then capture."
    read -r answer
    /usr/sbin/screencapture -i "$results/$phase-resized.png"
    if [ "$phase" = integrated ]; then
        session=$(sed -n 's/^Original desktop session: \([^ ]*\).*/\1/p' "$results/$phase.log" | tail -1)
        test -n "$session"
        python3 -IB "$root/runtime/lds/native-fault.py" "$session" "$child"
        echo "Record any flashes, missing app windows, input or recovery failures."
    fi
    echo "Record observations (PASS/FAIL/UNVERIFIED with details):"
    read -r answer
    printf '%s %s\n' "$phase" "$answer" >>"$results/observations.txt"
    echo "Quit using the original desktop Shut Down command and wait for the process to exit."
    wait "$child" || { echo "nonzero exit for $phase" >>"$results/observations.txt"; exit 1; }
done
echo "Captures and observations saved to $results. Review both screenshots and interactions before acceptance."
echo "Disposable profile retained at $trial for fault investigation."
