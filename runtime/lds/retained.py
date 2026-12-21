# SPDX-License-Identifier: AGPL-3.0-or-later
"""Shared retained session lifecycle for both launch paths."""
import asyncio as a
import sys
import time
from pathlib import Path
HERE = Path(__file__).resolve().parent
sys.path[:0] = [str(HERE), str(HERE.parent / "ipc")]
from budget import sample
from private import PrivateSession
from broker import Broker
from client import IPCError

LDS = "org.lispm.lds"


class Retained:
    def __init__(self, workers=False):
        self.hub = PrivateSession(Broker(enable_rmr=workers))
        self.snapshot = {}
        self.saved = {}
        self.layout = {}
        self.control = None
        self.listener = None
        self.restarts = []
        self.desktop_path = None
        self.desktop_attempts = 0

    async def start(self, path=None):
        if path:
            self.listener = a.create_task(self.hub.broker.run_socket(path, announce=False))
            for _ in range(200):
                if self.listener.done():
                    await self.listener
                    raise RuntimeError("listener exited")
                if getattr(self.hub.broker, "_stop_event", None):
                    break
                await a.sleep(.01)
            else:
                raise TimeoutError("broker startup")
        else:
            await self.hub.start()
        if self.hub.broker.enable_rmr:
            for _ in range(200):
                if self.hub.broker.rmr_state == "online":
                    break
                await a.sleep(.025)
            else:
                raise TimeoutError("worker kernel readiness")
        self.control = await self.hub.client("org.lispm.checkpoint")
        await self.hub.launch("lds", retained=True)

    async def start_desktop(self, path):
        self.desktop_path = path
        self.desktop_attempts += 1
        await self.hub.terminate("desktop")
        await self.hub.launch("desktop", path)
        await self.control.call("org.lispm.desktop", "app.register",
                                {"id": "org.lispm.finder", "name": "Finder", "version": "1.0.0"})

    async def checkpoint(self):
        if self.hub.broker.pool:
            slots = sample(self.hub.broker.pool)
            self.hub.broker.usage = dict(limit=8, active=len(slots), slots=slots)
        layout = await self.control.call(LDS, "scene.catalog", {}, timeout_ms=1200)
        saved = {}
        for key in layout["keys"]:
            old = self.saved.get(key, {})
            state = await self.control.call(LDS, "scene.checkpoint",
                                            {"surface": key, "scene": old.get("scene")}, timeout_ms=1200)
            if not state:
                return
            saved[key] = dict(old, **state)
        self.layout, self.saved = layout, saved
        self.snapshot = saved.get("main", {})

    async def recover(self):
        now = time.monotonic()
        self.restarts = [t for t in self.restarts if now - t < 60]
        if len(self.restarts) >= 3:
            raise RuntimeError("LDS restart limit reached")
        self.restarts.append(now)
        await self.hub.terminate("lds")
        for _ in range(100):
            if LDS not in self.hub.broker.services:
                break
            await a.sleep(.01)
        await self.hub.launch("lds", retained=True)
        await self.restore()

    async def restore(self):
        for key, state in self.saved.items():
            await self.control.call(LDS, "scene.install", {
                "surface": key, "blob": state["blob"], "selected": state["selected"],
                "recover": state["scene"]})
        if self.layout:
            await self.control.call(LDS, "scene.sync", self.layout)

    async def monitor(self):
        while True:
            await a.sleep(.4)
            if self.listener and self.listener.done():
                await self.listener
                return
            if (self.desktop_path and self.desktop_attempts < 4 and
                    "org.lispm.desktop" not in self.hub.broker.services):
                try:
                    await self.start_desktop(self.desktop_path)
                except Exception as err:
                    print("Finder service unavailable:", err, file=sys.stderr)
            try:
                await self.checkpoint()
            except (OSError, ConnectionError, a.TimeoutError, IPCError):
                await self.recover()

    async def close(self):
        if self.control:
            await self.control.close()
        await self.hub.close()
        if self.listener:
            await a.gather(self.listener, return_exceptions=True)


async def stop_child(child):
    if child and child.returncode is None:
        try:
            child.terminate()
            await a.wait_for(child.wait(), 4)
        except ProcessLookupError:
            pass
        except a.TimeoutError:
            child.kill()
            await child.wait()
