#!/bin/sh
# SPDX-License-Identifier: AGPL-3.0-or-later
set -eu
cd "$(dirname "$0")"
export PATH="/opt/homebrew/bin:/usr/local/bin:$PATH"
out=$(mktemp -d "$PWD/../HostValidation.XXXXXX")
echo "Host validation results in $out"
(cd runtime/ipc && python3 -B -m unittest discover -v) >"$out/ipc.log" 2>&1 || echo "Review IPC errors"
python3 -IB sdk/native/files-test.py >"$out/files.log" 2>&1
python3 -IB sdk/native/host-read-test.py >"$out/reads.log" 2>&1
export LISPM_HOST_TRACE=1
exec "./Isolated Review.command" 2>"$out/host.log"
