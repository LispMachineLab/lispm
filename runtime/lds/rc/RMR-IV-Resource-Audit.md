# Resource audit
Admission is eight coordinating OS flock leases, not CPU scheduling or a hard RSS quota. Slot 0 reserved for broker, 1–2 primary, 3–7 shared; applications use only shared slots. Native kernel unchanged from GuideFix. Kernel accounting, cancellation and unwind are covered by focused regression. Slot files may not be replaced at runtime.

90-second mixed private-socketpair soak completed (see raw/soak.json). No measured whole-session resident memory due to sandbox ps EPERM. Child maxrss is the maximum observed child accounting, not sum of live processes, not physical footprint, heap or external model memory. SBCL heap per measured iteration and GC milliseconds are recorded in raw results; RSS and heap are different measures. No claim under 1 GB idle.

Native live audit (Terminal, outside sandbox; use launcher PID from shell):
```sh
LISPM_LDS=retained sh "Start LispM.command" &
session_pid=$!
python3 -IB runtime/lds/session_audit.py "$session_pid" --seconds 90 > session-90s.jsonl
```
Select 3600, 21600 or 86400 for 1h, 6h, 24h. Run during idle and a representative compilation/indexing/agent session separately. The observer samples descendant ps RSS/CPU and numeric lsof descriptors every 10s without signals; process-tree RSS double-counts shared pages. Detached descendants may escape tree sampling. Physical footprint and heap unavailable to this observer; use macOS Instruments/footprint and per-kernel metrics separately. No actual AI/model inference performed. Compare beginning/end PID sets, fd counts, RSS slope, and final cleanup, not only peak. Test orphan detection after clean shutdown separately.
