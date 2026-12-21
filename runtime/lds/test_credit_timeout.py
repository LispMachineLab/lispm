# SPDX-License-Identifier: AGPL-3.0-or-later
"""Hold every admission slot and check deadline, cancellation and wakeup."""
import contextlib
import fcntl
import os
from pathlib import Path
import signal
import subprocess
import sys
import tempfile
sys.path.insert(0, str(Path(__file__).resolve().parent))
from budget import create_pool
from test_budget import kernel


def check(root):
    pool = create_pool(root)
    p = subprocess.Popen([kernel], env=dict(os.environ, LISPM_IV_POOL=pool),
                         stdin=-1, stdout=-1, text=True)
    try:
        assert ":rmr-v3" in p.stdout.readline()
        with contextlib.ExitStack() as locks:
            for slot in Path(pool).iterdir():
                fcntl.flock(locks.enter_context(slot.open("r+b")), fcntl.LOCK_EX)
            p.stdin.write("(submit 1 echo 42 :ttl 100)\n(submit 2 echo 22 :ttl 3000)\n(cancel 2)\n")
            p.stdin.flush()
            lines = [p.stdout.readline().lower() for _ in range(2)]
            print(lines, flush=True)
            assert any("done 1 timeout" in line for line in lines)
            assert any("done 2 cancelled" in line for line in lines)
            p.stdin.write("(submit 3 echo 42 :ttl 3000)\n")
            p.stdin.flush()
        assert "done 3 success" in p.stdout.readline().lower()
        p.communicate("(quit)\n", timeout=3)
    finally:
        if p.poll() is None:
            p.kill()
            p.wait()


if __name__ == "__main__":
    signal.signal(signal.SIGALRM, lambda *_: sys.exit("timeout"))
    signal.alarm(10)
    with tempfile.TemporaryDirectory() as tmp:
        check(tmp)
