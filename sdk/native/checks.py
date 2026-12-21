# SPDX-License-Identifier: AGPL-3.0-or-later
import asyncio as a
import time
from pathlib import Path
from desktop_runtime import DesktopWindows, LDS
from session_usage import sample, cpu_percent
import json


async def smoke(c, owners, tasks):
    async def until(predicate):
        end = time.monotonic() + 9
        while not predicate():
            for t in tasks:
                if t.done():
                    t.result()
            if time.monotonic() > end:
                raise AssertionError(
                    [
                        (
                            o.row["id"],
                            o.busy,
                            o.events.qsize(),
                            [str(w["art"])[-350:] for w in o.windows.values()],
                        )
                        for o in owners
                    ]
                )
            await a.sleep(0.02)

    began = time.monotonic()
    await until(lambda: all(o.windows and not o.busy for o in owners))
    print(json.dumps({"owner_start_ms": (time.monotonic() - began) * 1000}))
    try:
        first = sample(required=[o.child.pid for o in owners])
        await a.sleep(0.5)
        second = sample(required=[o.child.pid for o in owners])
        print(
            json.dumps(
                dict(
                    footprint_bytes=second["footprint_bytes"],
                    processes=second["process_count"],
                    idle_cpu_pct=cpu_percent(first, second),
                )
            )
        )
    except OSError:
        print("ENVIRONMENT-BLOCKED process sampling")
    adapter = DesktopWindows(c)
    base=await c.handle("size 1 1024 720")
    await adapter.refresh()
    assert len(await adapter.compose(base))==2
    changes=adapter.visible
    assert len(changes) == len(c.owners) > 0
    print(
        "PASS installed supervised SBCL owners and retained LDS drawings",
        len(changes),
        flush=True,
    )
    assert all(o.editor.worker is None for o in owners)
    for o in owners:
        name = o.row["id"]

        def shows(text):
            return text in o.windows[1]["art"]

        async def event(phase, x=0, y=0, num=1):
            w = o.windows[num]
            reply = await o.call(
                "input.dispatch",
                event=dict(
                    kind="command",
                    nativeWindow=w["id"],
                    incarnation=w["incarnation"],
                    phase=phase,
                    x=x,
                    y=y,
                ),
            )
            assert reply["target"] == w["id"]

        async def click(x, y):
            await event("down", x, y)
            await event("up", x, y)

        if name == "org.example.counter":
            assert shows("Count   0")
            await click(55, 70)
            await until(lambda: shows("Count   1"))
            await event("key", 36)
            await until(lambda: shows("Count   2"))
            await event("key", 48)
            await event("key", 36)
            await until(lambda: shows("Count   0"))
        if name == "org.example.canvas":
            assert len(o.windows) == 2
            original = o.windows[1]["art"]
            await click(40, 40)
            await until(lambda: o.windows[1]["art"] != original)
            await o.configure("!window-op 1 size 420 250")
            await until(lambda: shows("width='420'"))
            for op in ("min", "restore", "hide", "show", "move", "focus"):
                await o.configure("!window-op 1 " + op + " 70 80")
        if name == "org.example.monitor":
            await click(60, 145)
            await until(lambda: shows("Waiting for RMR"))
            await click(204, 145)
            await until(lambda: shows("CANCELLED"))
            await click(60, 145)
            await until(lambda: shows("SUCCESS   42"))
            await click(360, 145)
            await until(lambda: shows("active-workers"))
            if c.workers:
                await click(340, 185)
                await until(lambda: shows("SUCCESS   500500"))
                print("PASS managed application worker")
        if name == "org.example.editor":
            await click(48, 99)
            await until(lambda: shows("OPEN   SUCCESS"))
            await click(170, 99)
            await until(lambda: shows("INSERT   SUCCESS"))
            await click(300, 99)
            await until(lambda: shows("Hello LispM") and shows("READ   SUCCESS"))
            await click(440, 99)
            await until(lambda: shows("SAVE   SUCCESS"))
            assert (
                (Path(o.row["support"]) / "Document.txt")
                .read_text()
                .endswith("Hello LispM")
            )
            o.editor.worker.kill()
            await o.editor.worker.wait()
            await click(310, 138)
            await until(lambda: shows("RECOVER   SUCCESS"))
        print("PASS", name, flush=True)
    for o in owners:
        for i in reversed(list(o.windows)):
            o.enqueue(f"close {i} 0 0")
    await a.gather(*tasks)
    assert not c.owners
    assert not any(
        k.startswith("sdk")
        for k in (await c.svc.control.call(LDS, "scene.catalog"))["keys"]
    )
    assert not c.svc.hub.broker.pending
    print("PASS cleanup", flush=True)
