#!/usr/bin/env python3
# SPDX-License-Identifier: AGPL-3.0-or-later
"""Pass three runtime/kernel paths, all built with the same SBCL."""
import json, os, subprocess, sys, tempfile
from pathlib import Path
from math import ceil
root = Path(__file__).resolve().parents[1]
if len(sys.argv) != 4:
    raise SystemExit("phase2.py upstream-kernel phase1-kernel phase2-kernel")
variants = list(zip(("original", "phase1", "phase2"), map(Path, sys.argv[1:])))
for i in range(7):
    for label, path in variants[i%3:] + variants[:i%3]:
        path = path.resolve()
        with tempfile.TemporaryDirectory() as home:
            env = dict(os.environ, HOME=home, LISPM_KERNEL_PROGRAM=str(path/"build/lispm-kernel"),
                       LISPM_RMR_RUNS="1")
            env.pop("EMACSLOADPATH", None)
            raw = subprocess.check_output(["emacs","-Q","--batch","-L","lisp","-l",
                                           str(root/"bench/rmr-compare.el")], cwd=path, env=env, timeout=20)
            print(json.dumps(dict(json.loads(raw), variant=label, run=i)), flush=True)
