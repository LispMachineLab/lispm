# Performance, stability and memory
Five alternating common kernel trials from the Git checkout using sh runtime/lds/compare.sh NEW_DIRECTORY. Median jobs/s, kernel hello startup and deadline response in ms. Echo percentiles pooled across 150 samples per configuration.

| build | jobs/s | startup | 50 ms deadline | echo p50/p95/p99 ms |
|---|---:|---:|---:|---|
| FinalRC baseline |307.222|17.103|50.418|0.315 / 0.525 / 0.812|
| Current local (rc.jsonl) |307.257|17.200|50.493|0.224 / 0.525 / 0.987|
| Current governed |296.145|18.412|50.525|0.320 / 0.665 / 1.042|

Kernel source unchanged. Throughput effectively flat, governed throughput about 3.6% lower. Local p99 echo rose by 0.175 ms. One batch suspension produced service input/poll/SVG decode 1.405/1.781/2.669 ms vs historical FinalRC 3.797/5.062/6.230. The previous tail increase did not recur in this sample. Different system load and overlapping soak prevent causal attribution. No native presentation latency measurement. Desktop recovery 305.447 ms and LDS 765.145 ms vs historical 408.946 and 970.273. App restart and explicit fresh open 1778.402 ms vs 1780.445.

90s private mixed soak 91.317s, 350 tasks in 25 rounds, zero task errors/timeouts, 1087 batches, peak observed 4 leases, no ending slot assertion failure. Service list p50/p95/p99 0.318/0.512/0.765 ms. Child CPU 105.839s. Child maxrss 103120896 bytes. Batch load peak medians in bytes editor/viewer/shared 94633984/60506112/59768832 vs FinalRC 94650368/60473344/58851328. ps EPERM prevented session RSS. No physical footprint, external model, native GUI or 24h claim. Existing session_audit.py accepts launcher PID and --seconds 90, 3600, 21600 or 86400. Capture FD, process tree, RSS and post-shutdown checks separately on a real login.
