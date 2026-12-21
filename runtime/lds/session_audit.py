# SPDX-License-Identifier: AGPL-3.0-or-later
"""Observe the live supervised session. Does not signal or alter any process."""
import argparse
import json
import subprocess
import time

def sample(root):
    raw = subprocess.check_output(["/bin/ps", "-axo", "pid=,ppid=,rss=,%cpu="], text=True)
    entries = {}
    for line in raw.splitlines():
        pid, parent, rss, cpu = line.split()
        entries[int(pid)] = (int(parent), int(rss), float(cpu))
    if root not in entries:
        raise RuntimeError("session PID absent")
    pids = {root}
    while True:
        new = {p for p, row in entries.items() if row[0] in pids}
        if new <= pids:
            break
        pids |= new
    # Count numeric descriptors only; lsof also reports cwd, txt and mappings.
    # If a process exits during sampling, the result is observational, not exact.
    fds = None
    fd_error = None
    try:
        res = subprocess.run(["/usr/sbin/lsof", "-nP", "-a", "-p",
                              ",".join(map(str, sorted(pids))), "-Fpf"],
                             capture_output=True, text=True, timeout=10)
        if res.returncode != 0:
            fd_error = res.stderr.strip() or "lsof returned nonzero"
        else:
            fds = sum(line[1:].isdigit() for line in res.stdout.splitlines() if line.startswith("f"))
    except (OSError, subprocess.SubprocessError) as err:
        fd_error = str(err)
    threads = None
    try:
        raw_threads = subprocess.check_output(
            ["/bin/ps", "-M", "-p", ",".join(map(str, sorted(pids))), "-o", "pid="],
            text=True, timeout=10)
        counts = [line.strip() for line in raw_threads.splitlines() if line.strip()]
        if counts and set(counts) == set(map(str, pids)):
            threads = len(counts)
    except (OSError, subprocess.SubprocessError):
        pass
    return {"threads_ps_M": threads, "process_count": len(pids), "pids": sorted(pids), "summed_rss_KiB": sum(entries[p][1] for p in pids),
            "summed_ps_cpu_percent": sum(entries[p][2] for p in pids),
            "numeric_fds": fds, "fd_error": fd_error,
            "physical_footprint": None, "heap_bytes": None}

if __name__ == "__main__":
    parser = argparse.ArgumentParser()
    parser.add_argument("pid", type=int)
    parser.add_argument("--seconds", type=int, choices=[90,3600,21600,86400], default=90)
    args = parser.parse_args()
    start = time.monotonic()
    while time.monotonic()-start < args.seconds:
        print(json.dumps({"elapsed_s": time.monotonic()-start, **sample(args.pid)}), flush=True)
        time.sleep(min(10, max(0, args.seconds-(time.monotonic()-start))))
