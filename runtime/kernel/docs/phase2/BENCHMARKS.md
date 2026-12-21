# Measurements on macOS arm64

Emacs 31.1 and SBCL 2.6.11. Seven rotated runs per variant. Nearest rank p50 / p95 / p99. Small sample tails often equal the maximum. Some tests ran concurrently. Measures kernel hello, SBCL dynamic heap bytes, Emacs CPU seconds over 250 ms idle, echo round trips, 40 concurrent 12 ms waits per run, timer intervals under load, observed 50 ms deadline and rejected requests per 80 submissions. Timer intervals are an event-loop proxy. No graphical frame latency was measured.

| Metric | Upstream | Phase I | Phase II |
|---|---|---|---|
| startup_ms | 30.518055 / 37.925005 / 37.925005 | 29.920101 / 34.771919 / 34.771919 | 31.05998 / 32.505989 / 32.505989 |
| heap_bytes | 43203296 / 43203296 / 43203296 | 43203984 / 43203984 / 43203984 | 43245360 / 43245360 / 43245360 |
| idle_client_cpu | 3.5e-05 / 3.8e-05 / 3.8e-05 | 3.6e-05 / 4e-05 / 4e-05 | 3e-05 / 4.7e-05 / 4.7e-05 |
| echo_ms | 0.357866 / 0.535965 / 0.842094 | 0.358105 / 0.544071 / 0.854969 | 0.253916 / 0.535965 / 0.902176 |
| jobs_s | 307.443944 / 310.40235 / 310.40235 | 307.332995 / 308.036082 / 308.036082 | 306.97479 / 310.284666 / 310.284666 |
| timer_ms | 5.01585 / 5.172014 / 5.251884 | 5.009174 / 5.170107 / 5.215168 | 5.012035 / 5.14102 / 5.282164 |
| timeout_ms | 1000.590086 / 1000.747919 / 1000.747919 | 50.457001 / 50.586939 / 50.586939 | 50.415993 / 50.580978 / 50.580978 |
| rejected | 16 / 16 / 16 | 16 / 16 / 16 | 16 / 16 / 16 |
| chain_ms | unavailable | 83.729982 / 90.610981 / 92.928171 | 4.831076 / 11.679173 / 12.311935 |

The graph test submits 48 sequentially dependent echoes, after one warmup, 20 repetitions per client. Phase I uses its named service. Phase II uses the native graph on an ordinary connection. Timings include client bookkeeping and delivery. Upstream has no equivalent DAG API.

Short run completion {'event': 'complete', 'elapsed': 30.33592, 'submitted': 39110}

Injected crash to next successful reply in ms, including independent harness restart [28.544541, 30.658417, 30.658417]

See soak.jsonl for counts, individual heap samples, queue statistics, per-batch latency distributions and receipts. Null OS samples reflect unavailable ps. No desktop PID was attached.
