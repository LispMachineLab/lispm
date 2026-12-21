# SPDX-License-Identifier: AGPL-3.0-or-later
import asyncio as a
import json, sys, time, tempfile
from pathlib import Path

sys.path.insert(0, str(Path(__file__).resolve().parent))
from host import Retained, R, create_pool, IPCError
from budget import sample


async def main():
    s = Retained(workers=True)
    with tempfile.TemporaryDirectory() as d:
        b = s.hub.broker
        b.pool = create_pool(d)
        try:
            await s.start()
            c = await s.hub.application(
                "org.example.load",
                ["task.submit", "task.status", "task.cancel", "stats"],
            )

            async def submit(i, **kw):
                return await c.call(
                    R,
                    "task.submit",
                    dict(epoch=epoch, sequence=i, job="wait", value=4000, **kw),
                )

            async def status(t):
                return await c.call(R, "task.status", {"task": t["task"]})

            async def expect(coro, code):
                try:
                    await coro
                except IPCError as e:
                    assert e.code == code, e
                else:
                    raise AssertionError(code)

            epoch = b.epoch
            await expect(
                c.call(
                    R,
                    "task.submit",
                    dict(epoch=epoch, sequence=1, job="worker", value=1),
                ),
                "unauthorized",
            )
            t = await submit(1, priority=44, cost=16)
            u = await submit(2, dependencies=[t["task"]], cost=16)
            rejected = await submit(3)
            await status(t)
            await a.sleep(0.1)
            t, u, rejected = await a.gather(status(t), status(u), status(rejected))
            assert (
                t["kernelPriority"] == 44
                and t["kernelCost"] == 16
                and t["state"] == "running"
            ), t
            assert u["state"] == "blocked", u
            assert rejected["error"] == "application-budget", rejected
            assert sample(b.pool)
            print(
                "PASS observed kernel priority, cost, running/blocked, shared leases and budget rejection",
                flush=True,
            )
            await c.call(R, "task.cancel", dict(task=t["task"]))
            await a.sleep(0.1)
            failure = await status(u)
            assert (
                failure["state"] == "failed" and failure["error"] == "dependency-failed"
            ), failure
            tasks = [await submit(i) for i in range(4, 20)]
            await expect(submit(20), "saturated")
            start = time.monotonic()
            b.proc.kill()
            while b.epoch == epoch and time.monotonic() - start < 8:
                await a.sleep(0.02)
            assert b.epoch == epoch + 1
            lost = await a.gather(*(status(task) for task in tasks))
            assert all(row["state"] == "lost" for row in lost) and not b.pending
            await expect(submit(20), "stale")
            print(
                "PASS saturation and kernel crash, no replay, old epoch denied",
                time.monotonic() - start,
            )
            epoch = b.epoch
            await submit(21)
            await c.close()
            await a.sleep(0.1)
            assert not b.pending
            print("PASS disconnect cleanup")
        finally:
            await s.close()


a.run(main())
