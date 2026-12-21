# RMR IV performance measurements

Apple Silicon arm64, Darwin 27.2, SBCL 2.6.11, Emacs 31.1. Times are milliseconds unless indicated. Triples show pooled p50 / p95 / p99 by nearest rank. Other columns are medians of runs. These short runs are sensitive to host load.

## Protocol 1

Each version uses its own SBCL build and Emacs adapter with the same rmr-compare.el. Five runs each, 30 sequential echoes per run, 40 waits of 12 ms and one intentional 50 ms deadline per run. The timer requests 5 ms intervals. The saturation column counts rejections out of 80 submissions. The timeout column measures elapsed time to the callback, including the requested 50 ms.

| Version | Jobs/s | Echo round trip | Timer interval | Timeout | Rejected |
|---|---:|---|---|---:|---:|
| Upstream | 304.34 | 0.231 / 0.672 / 0.967 | 5.004 / 5.307 / 5.494 | 1000.455 | 16 |
| I | 304.79 | 0.274 / 0.762 / 1.212 | 5.007 / 5.279 / 8.997 | 50.597 | 16 |
| II | 304.17 | 0.285 / 0.948 / 1.540 | 5.004 / 5.235 / 5.437 | 50.476 | 16 |
| III | 307.29 | 0.369 / 0.930 / 1.518 | 5.007 / 5.190 / 5.271 | 50.537 | 16 |
| IV input | 307.17 | 0.330 / 0.722 / 1.021 | 5.006 / 5.207 / 5.343 | 50.403 | 16 |
| IV updated | 290.28 | 0.112 / 0.538 / 0.986 | 4.997 / 5.422 / 5.464 | 50.226 | 16 |

### Same-image follow-up

Six alternating pairs, input and updated adapters with one unchanged kernel binary. The order reverses every pair.

- base median 286.60 jobs/s, range 278.23 to 294.09.
- updated median 290.64 jobs/s, range 289.56 to 295.29.

## Concurrent tools

Three alternating pairs of runs per comparison with the same IV kernel. Four Clang -O2 compilations of a generated 1,000-function C file, four kernel source searches, four Codex scans of the temporary fixture directory, clangd --check and a two-second sleep. A batch buffer inserts and deletes text on a 10 ms timer with at most two outstanding priority-25 echoes. No network model, live LSP session or graphical input was used. All 14 tools completed in each final run.

| Policy | Seconds | Echo round trip | Timer interval | Mean queue ms | Max queue ms | Kernel CPU % | Heap MiB | GC ms | Errors / timeouts / rejected |
|---|---:|---|---|---:|---:|---:|---:|---:|---|
| Input | 3.614 | 0.095 / 0.330 / 1.450 | 9.941 / 10.385 / 10.477 | 0.118 | 20.082 | 5.20 | 47.52 | 5.0 | 0 / 0 / 0 |
| All exec as compute | 3.691 | 0.092 / 0.192 / 1.510 | 9.986 / 10.389 / 10.489 | 2.356 | 266.936 | 5.00 | 47.43 | 3.0 | 0 / 0 / 0 |
| Shared app, separate classes | 3.576 | 0.099 / 0.262 / 0.923 | 9.938 / 10.381 / 10.480 | 11.922 | 2201.471 | 4.92 | 47.07 | 3.0 | 0 / 0 / 0 |
| Separate budgets | 3.606 | 0.113 / 0.267 / 0.887 | 9.939 / 10.412 / 10.492 | 1.100 | 150.932 | 5.26 | 46.58 | 3.0 | 0 / 0 / 0 |

The two intermediate policies are exploratory runs. Only Input and Separate budgets form the final paired comparison. Queue time covers all dispatched requests, including probes. CPU measures SBCL process time relative to one core and excludes compiler children. Heap is final SBCL dynamic usage. GC is cumulative kernel GC time during a run. Individual stop times and isolated scheduling overhead were not instrumented. Echo includes transport, dispatch, the job and callback.

The governor compares the number of running jobs of an application with each incoming class threshold. Putting language tools, generic subprocesses and compilers in one application made a two-second sleep occupy a compiler slot. Independent application identifiers remove that interaction. Compiler concurrency remains capped at two, so queueing is still higher than unclassified execution. No scheduler constants or GC internals were changed. The protocol-1 wait probe has no application labels and cannot measure this tradeoff.
