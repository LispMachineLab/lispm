# SPDX-License-Identifier: AGPL-3.0-or-later
"""Host process failure. Probe mode uses inherited sockets exclusively."""
import asyncio as a
import sys
import os
import json
import tempfile
from pathlib import Path
sys.path.insert(0, str(Path(__file__).resolve().parent))
from launch import Host, create_pool
from scene import pack


async def exercise(root, probe):
    create_pool(root)
    host = Host(root, probe=probe)
    cache = root / "display.json"
    blob = pack(dict(width=120, height=90, prefix="<svg>", suffix="</svg>",
                     icons=[["home", [0,0,20,20], "A", "B"]], steps=[["home","home"]]*2))
    cache.write_text(json.dumps([dict(keys=["main"], visible=["main"], focus="main"),
                                 {"main":dict(scene="seed", blob=blob, selected="home", sequence=1)}]))
    async def restored(previous):
        for _ in range(75):
            state = json.loads(cache.read_text())[1]["main"]
            if state["scene"] != previous:
                assert state["selected"] == "home" and not state["online"]
                return state["scene"]
            await a.sleep(.05)
        raise AssertionError("host never refreshed the recovered scene")
    monitor = None
    try:
        await host.start()
        monitor = a.create_task(host.monitor())
        epoch = await restored("seed")
        for _ in range(2):
            pids = json.loads((root / "workers").read_text())
            old = host.child
            old.kill()
            await old.wait()
            for _ in range(250):
                if monitor.done():
                    await monitor
                if (host.child is not old and host.ready == host.generation and (root / "current").read_text().endswith(
                        "host%d.sock" % host.generation)):
                    break
                await a.sleep(.05)
            else:
                raise TimeoutError("host restart")
            epoch = await restored(epoch)
            for _ in range(50):
                for pid in list(pids):
                    try:
                        os.kill(pid, 0)
                    except ProcessLookupError:
                        pids.remove(pid)
                if not pids:
                    break
                await a.sleep(.1)
            assert not pids, ("surviving test children", pids)
            if not probe:
                from client import IPCClient
                c = IPCClient((root / "current").read_text(), client="org.lispm.test")
                try:
                    await c.connect()
                    assert (await c.ping())["pong"]
                    assert (await c.discover("org.lispm.lds"))["services"]
                finally:
                    await c.close()
        print("Two host restarts passed", "socketpair only" if probe else "filesystem")
    finally:
        if monitor:
            monitor.cancel()
            await a.gather(monitor, return_exceptions=True)
        await host.close()


if __name__ == "__main__":
    with tempfile.TemporaryDirectory(dir="/tmp") as tmp:
        a.run(exercise(Path(tmp), "--filesystem" not in sys.argv))
