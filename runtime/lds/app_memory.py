# SPDX-License-Identifier: AGPL-3.0-or-later
"""Darwin RSS sampling. Keep individual batch peaks separate from live totals."""
from pathlib import Path
import os
import sys
import tempfile
import subprocess
import statistics
import time
import json

sys.path.insert(0, str(Path(__file__).resolve().parent))
from launch import application_environment, ROOT


def tree(pid):
    rows = subprocess.check_output(["/bin/ps", "-axo", "pid=,ppid=,rss="], text=True)
    rows = [tuple(map(int, row.split())) for row in rows.splitlines() if row.strip()]
    group = {pid}
    while True:
        children = {p for p, parent, rss in rows if parent in group}
        if children <= group:
            break
        group |= children
    sizes = {p: rss for p, _, rss in rows if p in group}
    if pid not in sizes:
        raise RuntimeError("session exited")
    return {"rss_KiB": sum(sizes.values()), "processes": sizes}


def batch():
    with tempfile.TemporaryDirectory(dir="/tmp") as tmp:
        env = application_environment(dict(os.environ, HOME=tmp, LISPM_APP_HOME=tmp))
        env.pop("LISPM_LDS_ENDPOINT", None)
        for name, lib in [("editor", "lispm-desktop"), ("viewer", "lispm-finder"),
                          ("shared", "runtime/lds/app-host.el")]:
            samples = []
            for i in range(5):
                start = time.monotonic()
                pid = os.posix_spawnp("emacs", ["emacs", "-Q", "--batch", "-l", lib,
                    "--eval", "(garbage-collect)"], env)
                _, status, info = os.wait4(pid, 0)
                if status:
                    raise RuntimeError(name)
                samples.append([round(1000*(time.monotonic()-start), 2), info.ru_maxrss])
            print(json.dumps(dict(component=name, batch_load_exit_ms_peak_bytes=samples)))


if __name__ == "__main__":
    if len(sys.argv) == 1:
        batch()
    else:
        values = []
        for i in range(10):
            result = tree(int(sys.argv[1]))
            print(json.dumps(result), flush=True)
            values.append(result["rss_KiB"])
            time.sleep(1)
        print("Median summed RSS MiB", statistics.median(values)/1024)
