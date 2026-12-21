#!/bin/sh
set -eu
cd "$(dirname "$0")/../../.."
seconds=${1:?duration}
out=${2:?new directory}
case "$seconds" in 90|3600|21600|86400) ;; *) exit 2;; esac
mkdir "$out"
sh runtime/lds/endurance.sh "$seconds" "$out/load" &
load=$!
end=$(($(date +%s)+seconds))
rc=0
while [ "$(date +%s)" -lt "$end" ]; do
  sh runtime/lds/esl/run.sh >>"$out/documents.log" 2>&1 || { rc=1; break; }
  sleep 3
done
wait "$load" || rc=1
echo "$rc" >"$out/exit"
exit "$rc"
