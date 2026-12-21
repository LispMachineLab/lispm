# RMR IV regression and performance report

16 December 2026 · macOS arm64 · SBCL 2.6.11 · Emacs 31.1. See RMR-IV-Release.md for reproduction. Release acceptance remains open.

| Test | Actual outcome |
|---|---|
| Kernel build target, strict Elisp compile, Monitor build and probe | Passed |
| Original ERT and extended ERT | 14/14 and 20/20 including original cases. Aging, dependency failure, ownership, parallelism, compilation, cancellation, deadlines, crash loop, no replay, checkpoint and audit |
| Native scheduler | 6 tests, 33 checks passed |
| Private transport | 13/13 socketpair cases, router 4/4, inherited channels and session 1/1 passed |
| Launch, IV adapter, smoke | 6/6, 3/3 and 2/2 passed |
| Complete SBCL | 111 tests, 1845 checks, zero failed assertions, two Unix bind errors in reconnect and duplicate listener guard |
| Complete Emacs | 66/67 passed. Agent socket reconnect timed out under Unix bind denial |
| Native listener | TCP loopback probe passed. Unix bind EPERM. All 7 IPC, 4 LDS, 4 desktop and 2 lifecycle cases blocked before assertions |
| New retained tests | 4/4 ERT and 6/6 Python passed including Finder export, multi-surface state, visibility, destruction, stale rejection, repeated reconnect and recovery. Original Platinum desktop SVG exact on three fixtures. PNG raster comparison passed |
| Graphical suspension | Unix listener denied before windows opened. Physical mouse, frame rendering, presentation latency and real AppKit parity unverified |
| Emacs 32 | Unavailable. 31.1 refused by version gate |
| Mixed workload | 14/14 completed in 4.473 s. Four clang builds, four searches, four Codex session scans, clangd check, sleep and editor timer. No live AI models |

The first full suite aborted in SBCL listener threads and an Emacs download sentinel reported a missing archive. After exception propagation and download completion hardening both suites reached their ends. The unified script returned nonzero. Endpoint and service tests were rerun after viewer routing changes. The mixed probe was run separately before inclusion in the validator. No clean native run of the final script.

## Performance comparison

Raw JSON lines under runtime/lds/results. upperf, perf and fperf use the same runtime/kernel/bench/rmr-compare.el with the corresponding adapter and kernel, five runs per version. Run with LISPM_RMR_RUNS=5 and LISPM_KERNEL_PROGRAM pointing at the matching built executable, using emacs -Q --batch -L runtime/kernel/lisp -l runtime/kernel/bench/rmr-compare.el. Upstream revision 0c11a3a was built from Git. The previous and final IV runs share unchanged scheduler code. The benchmark does not start a graphical desktop. Rates, startup and timeout are medians. Echo percentiles are pooled nearest rank. All times in ms.

| Revision | Jobs/s | Startup | Echo p50 / p95 / p99 | 50 ms deadline callback | Heap bytes |
|---|---:|---:|---|---:|---:|
| Upstream | 308.12 | 30.770 | 0.177 / 0.486 / 1.090 | 1000.448 | 43203200 |
| Previous IV | 308.60 | 14.417 | 0.111 / 0.437 / 0.507 | 50.204 | 43279344 |
| Final tree | 307.99 | 28.974 | 0.283 / 0.598 / 0.973 | 50.488 | 43279344 |

All rejected 16 of 80 saturation requests. Throughput was 0.20% below previous IV. Startup and echo tails worsened versus the previous run. The short non-interleaved runs cannot attribute that change to LDS. Deadline response remained much faster than upstream. Timer p99 was 5.265 ms versus 5.228 ms previously.

The mixed sample in load recorded 461 dispatches, 695785 microseconds cumulative queue time, maximum 265223 microseconds, 4.46% kernel CPU, 49887616 heap bytes and 5 ms GC. Heap is not process RSS. No isolated incremental CPU or memory cost for the full display stack, shutdown distribution, production application latency or long-duration leak measurement.

The final batch control confirmed SIGSTOP for 60.001 s. Finder in another Elisp process listed a disposable folder, entered it and navigated back. Independent RMR echo elapsed 0.579 and 0.631 ms at seconds 3 and 45. Desktop service restart to app listing took 509 ms. LDS restart to matching checkpoint took 611 ms including polling. Input plus poll and SVG decode over socketpairs for 60 events measured 3.700 / 5.437 / 5.814 ms. An earlier integrated run had p99 10.138 ms. The old baseline measured 4.994 / 6.008 / 6.399 ms without these extra fault probes. This tests service availability and excludes recovery waiting and screen presentation. The standalone Finder probe and SBCL lifecycle were exercised separately from the unverified GUI bridge.
