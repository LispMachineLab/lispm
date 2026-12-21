"""Run alternating client measurements with one fixed native kernel.

Usage: python3 bench/rmr-paired.py /path/to/upstream/runtime/kernel /path/to/lispm-kernel
SPDX-License-Identifier: AGPL-3.0-or-later
"""
import json
import os
from pathlib import Path
import subprocess
import sys
import tempfile

root = Path(__file__).resolve().parents[1]
before = Path(sys.argv[1]).resolve()
program = Path(sys.argv[2]).resolve(strict=True)
driver = root / "bench/rmr-compare.el"
for i in range(8):
    variants = [("base", before), ("modified", root)]
    for label, directory in (variants if i % 2 == 0 else reversed(variants)):
        with tempfile.TemporaryDirectory() as home:
            env = dict(os.environ, HOME=home, LISPM_KERNEL_PROGRAM=str(program),
                       LISPM_RMR_RUNS="1")
            env.pop("EMACSLOADPATH", None)
            args = ["emacs", "-Q", "--batch", "-L", str(directory / "lisp"), "-l", str(driver)]
            with subprocess.Popen(args, cwd=directory, env=env, stdout=subprocess.PIPE) as p:
                raw = p.stdout.read()
                _, status, resource = os.wait4(p.pid, 0)
                p.returncode = os.waitstatus_to_exitcode(status)
                if p.returncode:
                    raise SystemExit(p.returncode)
                row = json.loads(raw)
                row.update(variant=label, pair=i,
                           client_peak_rss_bytes=resource.ru_maxrss * (1 if sys.platform == "darwin" else 1024))
                print(json.dumps(row), flush=True)
