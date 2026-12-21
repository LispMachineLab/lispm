# Darwin arm64 service results
Five alternating trials, medians. Times in ms. Echo p95 uses nearest rank within each 30-sample run. Private IPC uses 100 measured requests per round after ten warmups and the same local kernel binary. Upstream lacks the IV broker.

|Build|jobs/s|kernel echo p95|deadline response|kernel startup|private IPC p50/p95/p99|
|---|---:|---:|---:|---:|---|
|Upstream 0c11a3a|307.596|0.241|1000.242|14.197|N/A|
|FinalRC|307.375|0.152|50.310|15.157|0.2356/0.2604/0.2822|
|OriginalDesktop|307.177|0.150|50.190|15.222|0.2333/0.2702/0.2899|
|Integration|309.566|0.453|50.330|15.010|0.2310/0.2622/0.2900|
|Integration with admission pool|305.495|0.243|50.242|15.861|unmeasured|

Throughput and private IPC p95 meet the relative targets against OriginalDesktop. Direct kernel echo p95 rose 202 percent. Kernel and broker source unchanged. Overlapping test workloads and separate builds confound attribution. No timing evidence for GUI or filesystem IPC. Service recovery observations are single samples, insufficient to certify non-regression.
