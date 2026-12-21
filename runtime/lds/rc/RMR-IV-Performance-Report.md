# Performance · actual results
Apple Silicon Darwin arm64, GNU Emacs 31.1, SBCL 2.6.11. Common protocol-1 benchmark runtime/kernel/bench/rmr-compare.el; five alternating rounds for each configuration. Raw individual measurements in raw/compare/*.jsonl (reproduce with sh runtime/lds/compare.sh NEW_DIRECTORY using Git bundle history). Upstream revision 0c11a3a, GuideFix efc2225, RC current worktree with unchanged kernel source, governed RC with eight-slot pool. Benchmarks ran after validator ended.

| Configuration | jobs/s median | Kernel startup ms median | Echo p50/p95/p99 ms | Timer p50/p95/p99 ms | 50 ms deadline median response ms | SBCL heap MiB median |
|---|---:|---:|---|---|---:|---:|
| Upstream |305.01|17.22|0.236 / 0.458 / 0.862|5.011 / 5.149 / 5.292|1000.60|41.20|
| GuideFix |307.38|19.71|0.297 / 0.566 / 0.908|5.005 / 5.158 / 5.218|50.47|41.28|
| RC local |307.25|18.48|0.263 / 0.552 / 0.886|5.011 / 5.129 / 5.214|50.49|41.28|
| RC governed |298.98|15.82|0.367 / 0.701 / 1.222|5.006 / 5.190 / 5.256|50.52|41.28|

Local throughput essentially unchanged versus GuideFix (-0.04% median); governed coordination -2.69% versus RC local. Kernel startup is hello latency, not desktop launch. Echo is kernel protocol roundtrip, timer is Emacs scheduled callback, not physical GUI presentation. Deadline re-arm improvement was inherited, not new. A saturation run rejected 14 instead of usual 16 due to concurrent completion; no claim of deterministic rejection count. No significant speedup claim; unchanged kernel source, small variations likely scheduling noise.

90s mixed workload (private socketpair, concurrently with native suite, not a controlled idle benchmark): 91.946s, 25 rounds, 350 tasks, 0 errors, 0 timeouts, 1,091 batches, peak observed 5 admission slots. List p50/p95/p99 0.328/0.597/1.621 ms. Five parallel 20ms waits batch 42.270/42.977/63.106 ms. Service startup 0.318s, shutdown 0.009s. Child CPU seconds 107.156, child maxrss 103,874,560 bytes. Raw per-round heap, GC, queue and rejection counts in soak.json. No process-wide RSS from ps (EPERM), no graphical present latency.

60.002s batch/private-socketpair suspension: service input+poll+SVG decode p50/p95/p99 4.145/5.394/5.672 ms; desktop service recovery 408.585 ms; LDS recovery 971.650 ms; host crash and fresh explicit open 1781.838 ms (separate test). These are service-level figures, not visual latency. Earlier baseline results are historical and not used to infer GUI differences.

Batch library-load/exit peak RSS (five samples each; from native-final.log): editor median 94,568,448 bytes, viewer 60,388,480 bytes, shared host 58,802,176 bytes. Not additive session idle footprint. Actual GUI startup, physical memory, external AI inference and live agent performance remain unverified.
