# Measurements on macOS arm64

The same installed ARM64 kernel (SBCL 2.6.9, protocol 1) served both clients. Emacs 31.1 ran in batch with a private HOME. See rmr-results/identity.txt for the binary and source identities. Numbers below are observations from this machine. Background system activity was uncontrolled.

## Alternating runs

Run `python3 bench/rmr-paired.py /path/to/base/runtime/kernel "$K"` from runtime/kernel. The driver alternates order for 8 pairs of fresh processes. Each trial waits for hello, samples SBCL dynamic usage, sleeps 250 ms, performs 30 sequential echoes, submits 40 simultaneous 12 ms waits, saturates one owner with 80 waits, and submits a 3-second wait with a 50 ms client deadline. It waits through ordinary Emacs process events, without explicitly calling dispatch on a polling loop. Data are in paired.jsonl. before.jsonl and after.jsonl are separate exploratory samples of five runs each.

|Metric|Upstream|Modified|
|---|---:|---:|
|Median sidecar start to hello, ms|15.044|16.248|
|Median heap reported by stats, bytes|42,803,680|42,803,680|
|Median peak client RSS over trial, bytes|52,232,192|52,232,192|
|Median Emacs CPU over quiet 250 ms, µs|20|30|
|Echo end-to-end p50, ms (240 each)|0.123|0.154|
|Echo p95, ms|0.454|0.434|
|Successful wait jobs/s, median|289.14|291.39|
|Median 5 ms timer interval under load, ms|5.006|5.027|
|p95 timer interval, ms (215 each)|5.336|5.409|
|Rejected out of 80 for a single owner|16|16|
|Median elapsed to 50 ms timeout, ms|1,000.410|50.446|

Percentile index is floor(0.95 × count). CPU samples are near the clock resolution. A fresh-process hello is not desktop startup. Heap is not idle RSS. Peak RSS uses wait4 on the Emacs client. There are no reliable whole-desktop idle readings. Median startup, echo and timer intervals rose slightly, so these runs do not support a general speedup. The clear change is honoring short deadlines without unrelated incoming messages.

## Dispatch work under pressure

Run `sh bench/rmr-byte.sh /path/to/base/runtime/kernel "$K"`. The script byte-compiles both clients in temporary directories, uses real native wait jobs and confirms pending counts via stats. Each sample times 1,000 calls to dispatch with no new output to deliver. This isolates bookkeeping, not rendering or job completion. Seven samples per count. See byte.log, plus pressure-before.jsonl and pressure-after.jsonl for the source-loaded trials.

|Outstanding jobs|Base median ms per 1,000|Modified median ms per 1,000|
|---:|---:|---:|
|0|0.494|0.374|
|64|1.907|0.440|
|256|6.090|0.435|

At 256 requests the measured empty-slice CPU path took about 93% less elapsed time. The change avoids scanning 256 entries on every slice. Actual expired deadlines still require a scan.

## Failure recovery

The new regression kills its own disposable kernel connection with a running wait and a second queued task. The first callback receives lost and the second receives success exactly once. With an explicit 50 ms test backoff, elapsed time from disconnection to the next completed task was 68.098 ms in managed.log and 69.125 ms in byte.log. Production defaults to 250 ms. Upstream has demand-driven desktop recovery without this managed queue, so there is no comparable upstream recovery number for this test. The crash-loop fixture verifies exactly two retries when configured for two. GUI frame latency was not measured.
