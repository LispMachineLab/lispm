# SPDX-License-Identifier: AGPL-3.0-or-later
"""Restartable IPC host. The launcher, never this host, owns user editors."""
import asyncio as a
import json
import os
from pathlib import Path
import sys
import time

sys.path.insert(0, str(Path(__file__).resolve().parent))
from launch import Retained


def atomic(path, data):
    temp = path.with_suffix(".tmp")
    temp.write_text(data)
    temp.replace(path)


async def host(root, generation, probe=False, native=False):
    service = Retained(workers=True)
    service.hub.broker.pool = str(root / "slots")
    endpoint = root / ("host%d.sock" % generation)
    cache = root / "display.json"
    monitor = refresh = None
    parent = os.getppid()
    try:
        await service.start(None if probe else endpoint)
        await service.start_desktop(root / "desktop.json")
        if cache.exists():
            service.layout, service.saved = json.loads(cache.read_text())
            await service.restore()
        if not native and not probe and "desktop" not in service.saved:
            from desktop_scene import install
            await install(service)
        if not native and not probe:
            from desktop_scene import follow_settings
            refresh = a.create_task(follow_settings(service))
        monitor = a.create_task(service.monitor())
        atomic(root / "workers", json.dumps([service.hub.broker.proc.pid] +
                                             [p.pid for p in service.hub.children.values()]))
        atomic(root / "current", str(endpoint))
        last = None
        while os.getppid() == parent and not service.hub.broker.stopping:
            if monitor.done():
                await monitor
                raise RuntimeError("service monitor stopped")
            if service.layout:
                version = (service.layout, [(key, s["scene"], s["sequence"])
                                            for key, s in service.saved.items()])
                if version != last:
                    atomic(cache, json.dumps([service.layout, service.saved]))
                    last = version
            (root / "heartbeat").touch()
            await a.sleep(.25)
    finally:
        if refresh:
            refresh.cancel()
            await a.gather(refresh, return_exceptions=True)
        if monitor:
            monitor.cancel()
            await a.gather(monitor, return_exceptions=True)
        await service.close()


if __name__ == "__main__":
    a.run(host(Path(sys.argv[1]), int(sys.argv[2]), "--probe" in sys.argv, "--native" in sys.argv))
