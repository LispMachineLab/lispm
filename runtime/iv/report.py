# SPDX-License-Identifier: AGPL-3.0-or-later
"""Render the checked-in measurements, or pass a folder of fresh JSONL files."""
import json
import math
from pathlib import Path
import statistics
import sys

folder = Path(sys.argv[1]) if len(sys.argv) > 1 else Path(__file__).parent / "results/pre-native"


def load(name):
    return [json.loads(line) for line in (folder / (name + ".jsonl")).read_text().splitlines()]


def median(rows, key):
    return statistics.median(r[key] for r in rows)


def latency(rows, key):
    samples = sorted(v for r in rows for v in r[key])
    return " / ".join("%.3f" % samples[math.ceil(len(samples) * p / 100) - 1]
                      for p in (50, 95, 99))


print("""# RMR IV performance measurements

Apple Silicon arm64, Darwin 27.2, SBCL 2.6.11, Emacs 31.1. Times are milliseconds unless indicated. Triples show pooled p50 / p95 / p99 by nearest rank. Other columns are medians of runs. These short runs are sensitive to host load.

## Protocol 1

Each version uses its own SBCL build and Emacs adapter with the same rmr-compare.el. Five runs each, 30 sequential echoes per run, 40 waits of 12 ms and one intentional 50 ms deadline per run. The timer requests 5 ms intervals. The saturation column counts rejections out of 80 submissions. The timeout column measures elapsed time to the callback, including the requested 50 ms.

| Version | Jobs/s | Echo round trip | Timer interval | Timeout | Rejected |
|---|---:|---|---|---:|---:|""")
for name, label in zip(("0c11a3a", "f208142", "52f90aa", "ed4d45c", "78444e3", "last"),
                       ("Upstream", "I", "II", "III", "IV input", "IV updated")):
    rows = load(name)
    print("| %s | %.2f | %s | %s | %.3f | %d |" % (
        label, median(rows, "jobs_s"), latency(rows, "echo_ms"), latency(rows, "timer_ms"),
        median(rows, "timeout_ms"), median(rows, "rejected")))

print("\n### Same-image follow-up\n")
print("Six alternating pairs, input and updated adapters with one unchanged kernel binary. The order reverses every pair.\n")
for name in ("base", "updated"):
    rows = load("pair-" + name)
    print("- %s median %.2f jobs/s, range %.2f to %.2f." % (
        name, median(rows, "jobs_s"), min(r["jobs_s"] for r in rows), max(r["jobs_s"] for r in rows)))
print("""
## Concurrent tools

Three alternating pairs of runs per comparison with the same IV kernel. Four Clang -O2 compilations of a generated 1,000-function C file, four kernel source searches, four Codex scans of the temporary fixture directory, clangd --check and a two-second sleep. A batch buffer inserts and deletes text on a 10 ms timer with at most two outstanding priority-25 echoes. No network model, live LSP session or graphical input was used. All 14 tools completed in each final run.

| Policy | Seconds | Echo round trip | Timer interval | Mean queue ms | Max queue ms | Kernel CPU % | Heap MiB | GC ms | Errors / timeouts / rejected |
|---|---:|---|---|---:|---:|---:|---:|---:|---|""")
for name, label in (("end-before", "Input"), ("after", "All exec as compute"),
                    ("run-tuned", "Shared app, separate classes"), ("end-tuned", "Separate budgets")):
    if not (folder / (name + ".jsonl")).exists() and name in ("after", "run-tuned"):
        continue
    rows = load(name)
    print("| %s | %.3f | %s | %s | %.3f | %.3f | %.2f | %.2f | %.1f | %d / %d / %d |" % (
        label, median(rows, "seconds"), latency(rows, "echo_ms"), latency(rows, "timer_ms"),
        statistics.median(r["queue_us"] / r["dispatches"] / 1000 for r in rows),
        median(rows, "max_queue_us") / 1000, median(rows, "cpu_pct"),
        median(rows, "heap_bytes") / 1048576, median(rows, "gc_ms"),
        *(sum(r[k] for r in rows) for k in ("errors", "timeouts", "rejected"))))
print("""
The two intermediate policies are exploratory runs. Only Input and Separate budgets form the final paired comparison. Queue time covers all dispatched requests, including probes. CPU measures SBCL process time relative to one core and excludes compiler children. Heap is final SBCL dynamic usage. GC is cumulative kernel GC time during a run. Individual stop times and isolated scheduling overhead were not instrumented. Echo includes transport, dispatch, the job and callback.

The governor compares the number of running jobs of an application with each incoming class threshold. Putting language tools, generic subprocesses and compilers in one application made a two-second sleep occupy a compiler slot. Independent application identifiers remove that interaction. Compiler concurrency remains capped at two, so queueing is still higher than unclassified execution. No scheduler constants or GC internals were changed. The protocol-1 wait probe has no application labels and cannot measure this tradeoff.
""", end="")
