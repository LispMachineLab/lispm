# Regression and resource evidence
Five alternating common kernel runs via sh runtime/lds/compare.sh NEW_DIRECTORY in bundle checkout. Raw baseline = RC, rc = current local, governed = current pooled. Median jobs/s and startup/timeout ms, pooled echo p50/p95/p99 ms.

| Build | jobs/s | startup | deadline | echo |
|---|---:|---:|---:|---|
|RC|307.451|15.831|50.461|0.230 / 0.512 / 0.786|
|FinalRC|307.556|15.815|50.456|0.207 / 0.517 / 0.687|
|Governed|298.661|15.880|50.465|0.325 / 0.668 / 0.886|

Unchanged kernel, no meaningful local throughput change. Admission costs about 2.9%. Batch suspension 60.001s. Input/poll/SVG decode 3.797/5.062/6.230 ms vs prior RC 4.145/5.394/5.672. Tail increased in this single run. Desktop recovery 408.946 vs 408.585 ms, LDS 970.273 vs 971.650 ms, private app restart and fresh open 1780.445 vs 1781.838 ms. No screen presentation measurements.

Native validator batch load median peak bytes editor/viewer/shared 94650368/60473344/58851328 vs RC 94568448/60388480/58802176. Separate process peaks only. Standalone recheck used different Emacs launch environment, excluded. See rc/RMR-IV-Resource-Audit.md for 90s/1h/6h/24h tools. No 24h run. No session RAM target, leak-free guarantee or live AI result claimed.
