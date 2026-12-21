#!/bin/sh
set -eu
cd "$(dirname "$0")/../.."
seconds=${1:?90, 3600, 21600 or 86400}
out=${2:?new output directory}
case "$seconds" in 90|3600|21600|86400) ;; *) exit 2;; esac
mkdir "$out"
trial=$(mktemp -d /tmp/iv-load.XXXXXX)
export HOME="$trial" TMPDIR="$trial" LISPM_APP_HOME="$trial/profile" LISPM_SOAK_PROGRESS=1
audit=
if [ -n "${3:-}" ]; then
  python3 -IB runtime/lds/session_audit.py "$3" --seconds "$seconds" >"$out/session.jsonl" 2>"$out/session.err" &
  audit=$!
fi
rc=0
python3 -IB runtime/lds/soak.py --seconds "$seconds" >"$out/load.jsonl" 2>"$out/load.err" || rc=$?
if [ -n "$audit" ]; then wait "$audit" || rc=1; fi
printf 'load and optional audit exit %s\n' "$rc" >"$out/status"
exit "$rc"
