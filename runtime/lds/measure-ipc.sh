#!/bin/sh
set -eu
cd "$(dirname "$0")/../.."
trial=$(mktemp -d /tmp/iv-ipc.XXXXXX)
trap 'rm -rf "$trial"' EXIT
for rev in iv-independence-base iv-closure-base; do
  mkdir "$trial/$rev"
  git archive "$rev" runtime/ipc runtime/lds runtime/kernel | tar -xf - -C "$trial/$rev"
  mkdir -p "$trial/$rev/runtime/kernel/build"
  cp runtime/kernel/build/lispm-kernel "$trial/$rev/runtime/kernel/build/"
done
for n in 1 2 3 4 5; do
  order="iv-independence-base iv-closure-base current"
  if [ $((n%2)) = 0 ]; then order="current iv-closure-base iv-independence-base"; fi
  for rev in $order; do
    path="$trial/$rev"
    if [ "$rev" = current ]; then path=$PWD; fi
    python3 -IB - "$path" "$rev" "$n" <<'PY'
import sys,asyncio as a,time,json
sys.path.insert(0,sys.argv[1]+"/runtime/lds")
from launch import Retained
async def bench():
    s=Retained(workers=True)
    try:
        await s.start()
        c=s.control
        durations=[]
        for i in range(110):
            start=time.perf_counter_ns()
            row=await c.call("org.lispm.rmr","echo",{"value":i})
            assert "elapsed_ms" in row
            durations.append((time.perf_counter_ns()-start)/1e6)
        print(json.dumps(dict(revision=sys.argv[2],trial=sys.argv[3],ms=durations[10:])))
    finally:
        await s.close()
a.run(bench())
PY
  done
done
