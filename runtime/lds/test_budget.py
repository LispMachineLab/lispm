# SPDX-License-Identifier: AGPL-3.0-or-later
"""Exercise two real kernels across a shared lock namespace."""
import subprocess
import os
import tempfile
import time
from pathlib import Path
import sys
sys.path.insert(0, str(Path(__file__).resolve().parent))
from budget import create_pool, sample

kernel = Path(__file__).resolve().parents[1] / "kernel/build/lispm-kernel"


def exercise(root):
    pool = create_pool(root)
    children = []
    try:
        for role in ("primary", "broker"):
            child = subprocess.Popen([kernel, "--io-workers", "10"], env=dict(os.environ, LISPM_IV_POOL=pool,
                                     LISPM_IV_ROLE=role), stdin=-1, stdout=-1, text=True)
            children.append(child)
            assert ":rmr-v3" in child.stdout.readline()
            for i in range(1, 13):
                child.stdin.write(f'(submit {i} wait (:milliseconds 900) :owner {i} :generation 1 :priority 0 :application "org.test.a{i}" :workload :foreground :ttl 8000)\n')
            child.stdin.flush()
        time.sleep(.2)
        slots = sample(pool)
        print("concurrent occupied slots", slots, flush=True)
        assert slots == list(range(8))
        children[0].kill()
        children[0].wait(timeout=3)
        time.sleep(.1)
        assert not {1, 2}.intersection(sample(pool))
        child = children[1]
        output = []
        for line in child.stdout:
            output.append(line)
            if sum("(done " in x.lower() for x in output) == 12:
                break
        assert sum("success" in x.lower() for x in output) == 12, output
        child.communicate("(quit)\n", timeout=4)
        assert not sample(pool)
        print("crash reclamation, peer progress and drain passed")
    finally:
        for child in children:
            if child.poll() is None:
                child.kill()
                child.wait()


if __name__ == "__main__":
    import signal
    signal.signal(signal.SIGALRM, lambda *_: sys.exit("budget probe timeout"))
    signal.alarm(18)
    with tempfile.TemporaryDirectory() as tmp:
        exercise(tmp)
