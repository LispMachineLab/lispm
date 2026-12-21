# SPDX-License-Identifier: AGPL-3.0-or-later
"""Sustained dual-kernel control, CPU, compilation and agent-session load."""
import asyncio as a
import argparse
from collections import deque
import os
import sys
import resource
import time
import tempfile
import json
from pathlib import Path
sys.path.insert(0, str(Path(__file__).resolve().parent))
from launch import Retained, ROOT, create_pool, sample
from app_memory import tree


async def run(root, seconds):
    svc = Retained(workers=True)
    pool = svc.hub.broker.pool = create_pool(root)
    start = time.monotonic()
    client = monitor = child = None
    trials = deque(maxlen=10000)
    memory = deque(maxlen=10000)
    sample_error = None
    rounds = 0
    last_sample = 0
    try:
        await svc.start()
        await svc.start_desktop(root / "app.json")
        monitor = a.create_task(svc.monitor())
        client = await svc.hub.client("org.lispm.soak")
        env = dict(os.environ, LISPM_IV_POOL=pool, LISPM_IV_ROLE="primary",
                   LISPM_KERNEL_PROGRAM=str(ROOT / "runtime/kernel/build/lispm-kernel"))
        app, ipc, peaks = (deque(maxlen=20000) for _ in range(3))
        began = time.monotonic()
        while time.monotonic()-began < seconds:
            child = await a.create_subprocess_exec("emacs", "-Q", "--batch", "-L", "runtime/kernel/lisp",
                "-l", "runtime/iv/mixed.el", cwd=ROOT, env=env, stdout=-1)
            task = a.create_task(child.communicate())
            while not task.done():
                t = time.monotonic()
                await client.call("org.lispm.desktop", "app.list", {})
                app.append(1000*(time.monotonic()-t))
                t = time.monotonic()
                await a.gather(*(client.call("org.lispm.rmr", "wait", {"value": 20}) for _ in range(5)))
                ipc.append(1000*(time.monotonic()-t))
                peaks.append(len(sample(pool)))
                if sample_error is None and time.monotonic()-last_sample >= 10:
                    last_sample = time.monotonic()
                    try:
                        memory.append({"elapsed_s": last_sample-began, **await a.to_thread(tree, os.getpid()),
                                       "forwards": len(svc.hub.broker.forwards),
                                       "slots": peaks[-1]})
                    except (OSError, RuntimeError, __import__("subprocess").SubprocessError) as err:
                        sample_error = str(err)
                await a.sleep(.04)
            out, _ = await task
            if child.returncode:
                raise RuntimeError("mixed load failed")
            row = json.loads(out)
            rounds += 1
            trials.append({k:v for k,v in row.items() if not isinstance(v,list)})
            if os.getenv("LISPM_SOAK_PROGRESS") == "1":
                print(json.dumps(dict(round=rounds, phase="warmup" if rounds==1 else "steady",
                    elapsed=time.monotonic()-began, slots=peaks[-1], pending=len(client._pending),
                    forwards=len(svc.hub.broker.forwards), restarts=len(svc.restarts),
                    memory_error=sample_error, workload=trials[-1])), flush=True)
            if monitor.done():
                await monitor
                raise RuntimeError("monitor stopped")
        elapsed = time.monotonic()-began
        assert not client._pending and not svc.hub.broker.forwards
    finally:
        end = time.monotonic()
        if child and child.returncode is None:
            child.kill()
            await child.wait()
        if monitor:
            monitor.cancel()
            await a.gather(monitor, return_exceptions=True)
        if client:
            await client.close()
        await svc.close()
    assert not sample(pool)
    usage = resource.getrusage(resource.RUSAGE_CHILDREN)
    def quantiles(values):
        import math
        return [round(sorted(values)[math.ceil(p*len(values))-1], 3) for p in (.5,.95,.99)]
    print(json.dumps(dict(seconds=elapsed, startup=began-start, shutdown=time.monotonic()-end,
                          rounds=rounds, recent_trials=list(trials), rss_samples=list(memory), rss_error=sample_error,
                          sample_window=20000, peak_observed=max(peaks), batches=len(ipc),
                          list_ms=quantiles(app), wait20_batch_ms=quantiles(ipc),
                          child_maxrss=usage.ru_maxrss, cpu_seconds=usage.ru_utime+usage.ru_stime)))


if __name__ == "__main__":
    parser = argparse.ArgumentParser()
    parser.add_argument("--seconds", type=int, choices=[90, 3600, 21600, 86400], default=90)
    args = parser.parse_args()
    with tempfile.TemporaryDirectory() as tmp:
        a.run(a.wait_for(run(Path(tmp), args.seconds), args.seconds+100))
