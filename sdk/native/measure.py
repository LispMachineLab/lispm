# SPDX-License-Identifier: AGPL-3.0-or-later
"""Measure private manager endpoints separately from the upstream echo benchmark."""

import asyncio as a
import time, json, sys, tempfile
from pathlib import Path

sys.path.insert(0, str(Path(__file__).resolve().parent))
from host import Retained, R, create_pool


async def trial():
    s = Retained(workers=True)
    with tempfile.TemporaryDirectory() as root:
        s.hub.broker.pool = create_pool(root)
        try:
            await s.start()
            clients = [
                await s.hub.application(
                    "org.example." + name,
                    ["task.status", "task.submit", "task.cancel", "stats"],
                )
                for name in ("left", "right")
            ]
            clock = time.perf_counter
            epoch = s.hub.broker.epoch

            async def submit(c, i, ms, chunks=0):
                return await c.call(
                    R,
                    "task.submit",
                    dict(epoch=epoch, sequence=i, job="wait", value=ms, chunks=chunks),
                )

            async def done(c, t):
                while not t["terminal"]:
                    t = await c.call(R, "task.status", dict(task=t["task"]))
                return t

            async def run(c):
                timings = []
                for i in range(1, 101):
                    start = clock()
                    t = await submit(c, i, 0)
                    accepted = clock()
                    end = await done(c, t)
                    assert end["result"] == 0
                    timings.append(
                        [(accepted - start) * 1000, (clock() - start) * 1000]
                    )
                return timings

            start = clock()
            timings = await a.gather(*map(run, clients))
            rate = 200 / (clock() - start)
            c = clients[0]
            cancel = []
            for i in range(101, 121):
                t = await submit(c, i, 1500)
                start = clock()
                await c.call(R, "task.cancel", dict(task=t["task"]))
                assert (await done(c, t))["state"] == "cancelled"
                cancel.append((clock() - start) * 1000)
            start = clock()
            for i in range(121, 141):
                assert len((await done(c, await submit(c, i, 0, 64)))["events"]) == 64
            events = 1280 / (clock() - start)
            s.hub.broker.write("(stats)")
            await a.sleep(0.08)
            metrics = (await c.call(R, "stats"))["metrics"]
            print(
                json.dumps(
                    dict(
                        two_apps_s=rate,
                        submit_completion_ms=timings,
                        cancel_ms=cancel,
                        numeric_events_s=events,
                        metrics=metrics,
                    )
                ),
                flush=True,
            )
            for client in clients:
                await client.close()
        finally:
            await s.close()


for _ in range(3):
    a.run(trial())
