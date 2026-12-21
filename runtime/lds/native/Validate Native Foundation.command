#!/bin/sh
set -eu
cd "$(dirname "$0")"
export PATH="/opt/homebrew/bin:/usr/local/bin:$PATH"
if [ -f accept.py ]; then exec python3 -IB accept.py "$@"; fi
exec python3 -IB runtime/lds/native/accept.py "$@"
