#!/bin/sh
# SPDX-License-Identifier: AGPL-3.0-or-later
# Start the upstream Emacs desktop in this tree. Do not change the login environment.
set -eu
root=$(CDPATH= cd "$(dirname "$0")" && pwd -P)
PATH="$PATH:/opt/homebrew/bin:/usr/local/bin"
export PATH
# Import-only check: no GUI or socket listener is needed.
if [ "${1:-}" = --check ]; then
    exec python3 -IB "$root/runtime/lds/launch.py" "$@"
fi
gui=${LISPM_EMACS:-/Applications/Emacs.app/Contents/MacOS/Emacs}
if [ ! -x "$gui" ]; then gui=$(command -v emacs); fi
case "${LISPM_LDS:-native}" in
    native|retained)
        export LISPM_EMACS="$gui"
        exec python3 -IB "$root/runtime/lds/launch.py" "$@"
        ;;
    0|compat)
        echo "LispM recovery mode (without the supervised IPC/LDS session)." >&2
        exec python3 -IB "$root/runtime/iv/session.py" "$gui"
        ;;
    *) echo "Unknown LISPM_LDS mode; use native or compat." >&2; exit 2 ;;
esac
