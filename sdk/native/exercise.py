# SPDX-License-Identifier: AGPL-3.0-or-later
import asyncio as a, sys, time, tempfile, json
from pathlib import Path

sys.path.insert(0, str(Path(__file__).resolve().parents[2] / "runtime/lds"))
from retained import Retained, IPCError
from budget import create_pool
from broker import RMR_SERVICE as R
from client import IPCClient


async def denied(coro):
    try:
        await coro
    except IPCError as err:
        print("denied", err, flush=True)
        return
    raise AssertionError("unexpected grant")


async def main(duration):
    svc = Retained(workers=True)
    with tempfile.TemporaryDirectory() as root:
        svc.hub.broker.pool = create_pool(root)
        try:
            await svc.start()
            grants = ["task.submit", "task.status", "task.cancel", "stats"]
            first, other = [
                await svc.hub.application("org.example." + name, grants)
                for name in ("first", "other")
            ]
            epoch = (await first.call(R, "task.discover"))["epoch"]

            async def submit(c, seq, value, **kw):
                return await c.call(
                    R,
                    "task.submit",
                    dict(sequence=seq, job="wait", epoch=epoch, value=value, **kw),
                )

            async def wait(c, t):
                deadline = time.monotonic() + 65
                while not t["terminal"]:
                    assert time.monotonic() < deadline
                    t = await c.call(R, "task.status", dict(task=t["task"]))
                    if not t["terminal"]:
                        await a.sleep(0.02)
                return t

            spoof = IPCClient(
                lambda: svc.hub.endpoint(("org.example.first", "test", frozenset())),
                client="org.lispm.admin",
            )
            await denied(spoof.connect())
            await denied(
                first.call(R, "task.submit", dict(job="eval", epoch=epoch, sequence=1))
            )
            await denied(first.call("org.lispm.lds", "input"))
            await denied(
                first._request(
                    "register", dict(name="org.example.fake", methods=["fake"])
                )
            )
            t = await submit(first, 1, 1000)
            await denied(submit(first, 1, 10))
            await denied(other.call(R, "task.cancel", dict(task=t["task"])))
            await denied(submit(other, 1, 1, dependencies=[t["task"]]))
            await first.call(R, "task.cancel", dict(task=t["task"]))
            cancelled = await wait(first, t)
            print(cancelled, flush=True)
            assert cancelled["state"] == "cancelled"
            expired = await wait(first, await submit(first, 2, 500, ttl=40))
            print(expired, flush=True)
            assert expired["state"] == "timeout"
            start = time.monotonic()
            n = 3
            while True:
                ms = 41000 if n == 3 and duration >= 41 else 60
                t = await submit(first, n, ms, chunks=4, priority=10, cost=2, ttl=60000)
                u = await submit(first, n + 1, 12, dependencies=[t["task"]], ttl=61000)
                v = await submit(other, n, 20)
                jobs = await a.gather(wait(first, t), wait(first, u), wait(other, v))
                elapsed = time.monotonic() - start
                print(json.dumps(dict(elapsed=elapsed, jobs=jobs)), flush=True)
                assert [j["result"] for j in jobs] == [ms, 12, 20]
                assert [e["value"] for e in jobs[0]["events"]] == list(range(4))
                assert svc.hub.broker.epoch == epoch
                if elapsed >= duration:
                    break
                n += 2
                await a.sleep(0.2)
            await first.close()
            await other.close()
            print("PASS", elapsed)
        finally:
            await svc.close()


a.run(main(int(sys.argv[1]) if len(sys.argv) > 1 else 0))
