# SPDX-License-Identifier: AGPL-3.0-or-later
"""Tests of the independent LispM Display System service.

Each test starts a real Unified IPC broker and LDS as separate processes
and talks to LDS only through IPC.
"""
import asyncio as a
import os
import signal
import sys
import tempfile
import time
import unittest
from pathlib import Path

ROOT = Path(__file__).resolve().parents[2]
IPC = ROOT / "runtime/ipc"
sys.path.insert(0, str(IPC))
from protocol import (BACKPRESSURE, INVALID_REQUEST, NOT_FOUND, STALE,  # noqa: E402
                      UNKNOWN_METHOD)
from client import IPCClient, IPCError  # noqa: E402
from broker import Broker  # noqa: E402

KERNEL = ROOT / "runtime/kernel/build/lispm-kernel"
LDS = ROOT / "runtime/lds/lds.py"


class Stack:
    def __init__(self):
        self.tmp = tempfile.TemporaryDirectory(prefix="lispm-lds-")
        self.socket = str(Path(self.tmp.name) / "broker.sock")
        self.broker = Broker(KERNEL, enable_rmr=False)
        self.task = None
        self.lds = None

    async def start(self):
        self.task = a.create_task(self.broker.run_socket(self.socket, announce=False))
        deadline = time.monotonic() + 5
        while not getattr(self.broker, "_stop_event", None):
            if self.task.done():
                await self.task
            if time.monotonic() > deadline:
                raise RuntimeError("broker socket did not appear")
            await a.sleep(0.01)
        await self.start_lds()

    async def start_lds(self):
        self.lds = await a.create_subprocess_exec(
            "python3", "-I", str(LDS), "--broker", self.socket,
            stdout=a.subprocess.PIPE, stderr=a.subprocess.PIPE)
        await self.wait_service("org.lispm.lds", registered=True)

    async def stop_lds(self):
        if self.lds is not None and self.lds.returncode is None:
            self.lds.terminate()
            try:
                await a.wait_for(self.lds.wait(), 3)
            except a.TimeoutError:
                self.lds.kill()
                await self.lds.wait()
        self.lds = None

    async def wait_service(self, name, registered=True, timeout=8):
        probe = await self.client("org.lispm.test.probe")
        try:
            deadline = time.monotonic() + timeout
            while True:
                try:
                    services = (await probe.discover())["services"]
                    names = [s["name"] for s in services]
                    if (name in names) == registered:
                        return
                except IPCError:
                    pass
                if time.monotonic() > deadline:
                    raise RuntimeError("service %s never became registered=%s" % (name, registered))
                await a.sleep(0.05)
        finally:
            await probe.close()

    async def client(self, name="org.lispm.test.client"):
        c = IPCClient(self.socket, client=name)
        await c.connect()
        return c

    async def stop(self):
        await self.stop_lds()
        if self.task is not None:
            await self.broker.stop()
            await a.wait_for(self.task, 5)
        self.tmp.cleanup()


def attrs(display="d1", **kw):
    row = {"display": display, "width": 160, "height": 64,
           "cell_width": 8, "cell_height": 16, "cols": 20, "rows": 4,
           "title": "LispM"}
    row.update(kw)
    return row


class LDSServiceTests(unittest.IsolatedAsyncioTestCase):
    async def asyncSetUp(self):
        self.stack = Stack()
        await self.stack.start()

    async def asyncTearDown(self):
        await self.stack.stop()

    async def test_registration_info_and_stats(self):
        c = await self.stack.client()
        try:
            svc = (await c.discover("org.lispm.lds"))["services"][0]
            self.assertEqual(svc["version"], 1)
            self.assertIn("display.update", svc["methods"])
            info = await c.call("org.lispm.lds", "lds.info", {})
            self.assertEqual(info["service"], "org.lispm.lds")
            self.assertEqual(info["version"], 1)
            self.assertIn("intermediate", info["presentation"].lower())
            self.assertIn("GNU Emacs", info["presentation"])
            stats = await c.call("org.lispm.lds", "lds.stats", {})
            self.assertEqual(stats["service"], "org.lispm.lds")
            with self.assertRaises(IPCError) as ctx:
                await c.call("org.lispm.lds", "no.such.method")
            self.assertEqual(ctx.exception.code, UNKNOWN_METHOD)
        finally:
            await c.close()

    async def test_rendering_incremental_updates_and_stale_resync(self):
        c = await self.stack.client()
        try:
            await c.subscribe(["lds.*"])
            frames = c.event_queue("lds.frame")
            attached = await c.call("org.lispm.lds", "session.attach", attrs("d1"))
            self.assertEqual(attached["epoch"], 1)
            self.assertFalse(attached["resumed"])
            pres = await c.call("org.lispm.lds", "frame.present", {
                "display": "d1", "id": "desktop", "x": 8, "y": 16,
                "width": 80, "height": 32, "title": "LispM Desktop",
                "focused": True, "visible": True})
            self.assertTrue(pres["created"])
            self.assertEqual(pres["focused"], "desktop")
            surf = await c.call("org.lispm.lds", "surface.create", {
                "display": "d1", "id": "overlay", "kind": "panel",
                "x": 16, "y": 32, "width": 48, "height": 16, "z": 20,
                "visible": True, "title": "Overlay"})
            self.assertEqual(surf["cols"], 6)
            desktop_rev = pres["revision"]
            # draw text on the frame surface
            upd = await c.call("org.lispm.lds", "display.update", {
                "display": "d1", "surface": "desktop", "revision": desktop_rev,
                "ops": [{"op": "text", "x": 0, "y": 0, "text": "Hello",
                         "face": "bold", "fg": "#ffffff", "bg": "#000080"}]})
            self.assertEqual(upd["revision"], desktop_rev + 1)
            # stale base revision is rejected with a resync hint
            with self.assertRaises(IPCError) as ctx:
                await c.call("org.lispm.lds", "display.update", {
                    "display": "d1", "surface": "desktop", "revision": desktop_rev,
                    "ops": [{"op": "text", "x": 0, "y": 0, "text": "Old"}]})
            self.assertEqual(ctx.exception.code, STALE)
            self.assertTrue(ctx.exception.detail["snapshot_required"])
            self.assertEqual(ctx.exception.detail["revision"], upd["revision"])
            snap = await c.call("org.lispm.lds", "display.snapshot", {"display": "d1"})
            self.assertEqual(snap["revision"], upd["display_revision"])
            desktop = [s for s in snap["surfaces"] if s["id"] == "desktop"][0]
            self.assertEqual(desktop["text"][0][:5], "Hello")
            glyph = desktop["grid"][0][0]
            self.assertEqual(glyph["ch"], "H")
            self.assertEqual(glyph["face"], "bold")
            self.assertEqual(glyph["fg"], "#ffffff")
            self.assertEqual(glyph["bg"], "#000080")
            # first redisplay composes everything and reports changed runs
            first = await c.call("org.lispm.lds", "display.redisplay", {"display": "d1"})
            self.assertGreater(first["updates"], 0)
            frame = await a.wait_for(frames.get(), 2)
            self.assertEqual(frame["data"]["revision"], first["revision"])
            self.assertTrue(any("Hello" in row for row in frame["data"]["text"]))
            self.assertIn("updates", frame["data"])
            self.assertIn("desktop", frame["data"]["surfaces"])
            self.assertTrue(all(g.get("surface")
                                for run in frame["data"]["updates"]
                                for g in run["glyphs"]))
            # change one character, redisplay sends only that changed run
            overlay_text = await c.call("org.lispm.lds", "display.update", {
                "display": "d1", "surface": "overlay", "revision": surf["revision"],
                "ops": [{"op": "glyphs", "x": 0, "y": 0,
                         "glyphs": [{"ch": "X", "face": "bold", "fg": "#000"}]}]})
            self.assertEqual(overlay_text["revision"], 2)
            inc = await c.call("org.lispm.lds", "display.redisplay", {"display": "d1"})
            frame2 = await a.wait_for(frames.get(), 2)
            runs = frame2["data"]["updates"]
            self.assertEqual(len(runs), 1)
            self.assertEqual(runs[0]["glyphs"][0]["ch"], "X")
            self.assertEqual(runs[0]["width"], 1)
            self.assertEqual(runs[0]["y"], 2)
            self.assertEqual(runs[0]["x"], 2)  # overlay at cell (2,2) + (0,0)
            # second redisplay with no changes yields no glyph updates
            idle = await c.call("org.lispm.lds", "display.redisplay", {"display": "d1"})
            frame3 = await a.wait_for(frames.get(), 2)
            self.assertEqual(frame3["data"]["updates"], [])
            # incremental display sync
            sync = await c.call("org.lispm.lds", "display.sync", {
                "display": "d1", "revision": inc["revision"]})
            self.assertTrue(sync["up_to_date"])
            stale_sync = await c.call("org.lispm.lds", "display.sync", {
                "display": "d1", "revision": 0})
            self.assertFalse(stale_sync["up_to_date"])
            self.assertIn("snapshot", stale_sync)
            # configure moves the overlay; invalidate marks damage
            cfg = await c.call("org.lispm.lds", "surface.configure", {
                "display": "d1", "surface": "overlay", "x": 64, "y": 32})
            self.assertGreater(cfg["revision"], 2)
            inv = await c.call("org.lispm.lds", "display.invalidate", {
                "display": "d1", "rects": [{"x": 64, "y": 32, "width": 16, "height": 16}]})
            self.assertTrue(inv["damage"])
            destroyed = await c.call("org.lispm.lds", "surface.destroy", {
                "display": "d1", "surface": "overlay"})
            self.assertTrue(destroyed["destroyed"])
            listing = await c.call("org.lispm.lds", "surface.list", {"display": "d1"})
            self.assertNotIn("overlay", [s["id"] for s in listing["surfaces"]])
            with self.assertRaises(IPCError) as ctx:
                await c.call("org.lispm.lds", "surface.destroy", {
                    "display": "d1", "surface": "root"})
            self.assertEqual(ctx.exception.code, INVALID_REQUEST)
        finally:
            await c.close()

    async def test_fonts_images_input_routing_and_limits(self):
        c = await self.stack.client()
        try:
            await c.subscribe(["lds.*"])
            inputs = c.event_queue("lds.input")
            invalidations = c.event_queue("lds.invalidate")
            await c.call("org.lispm.lds", "session.attach", attrs("d2"))
            fpres = await c.call("org.lispm.lds", "frame.present", {
                "display": "d2", "id": "frame1", "x": 0, "y": 0,
                "width": 80, "height": 32, "title": "Editor", "focused": True})
            await c.call("org.lispm.lds", "surface.create", {
                "display": "d2", "id": "panel2", "kind": "panel",
                "x": 8, "y": 0, "width": 40, "height": 16, "z": 50})
            f = await c.call("org.lispm.lds", "font.register", {
                "name": "platinum-12", "family": "Chicago", "size": 12,
                "weight": "regular"})
            self.assertEqual(f["font"]["family"], "Chicago")
            fonts = await c.call("org.lispm.lds", "font.list", {})
            self.assertIn("platinum-12", [x["name"] for x in fonts["fonts"]])
            im = await c.call("org.lispm.lds", "image.register", {
                "id": "icon-finder", "width": 32, "height": 32, "format": "rgba",
                "sha256": "0" * 64, "data": "AAAA"})
            self.assertTrue(im["image"]["has_data"])
            imgs = await c.call("org.lispm.lds", "image.list", {})
            self.assertIn("icon-finder", [x["id"] for x in imgs["images"]])
            # image op renders placeholder glyph cells with the resource id
            fupd = await c.call("org.lispm.lds", "display.update", {
                "display": "d2", "surface": "frame1", "revision": fpres["revision"],
                "ops": [{"op": "image", "x": 0, "y": 0, "w": 2, "h": 1,
                         "resource": "icon-finder"}]})
            snap = await c.call("org.lispm.lds", "display.snapshot", {"display": "d2"})
            frame = [s for s in snap["surfaces"] if s["id"] == "frame1"][0]
            self.assertEqual(frame["grid"][0][0]["image"], "icon-finder")
            await c.call("org.lispm.lds", "display.redisplay", {"display": "d2"})
            # mouse input routes to the topmost surface under the coordinates
            mouse = await c.call("org.lispm.lds", "input.dispatch", {
                "display": "d2",
                "event": {"kind": "mouse", "x": 12, "y": 4, "button": 1}})
            self.assertEqual(mouse["target"], "panel2")
            ev = await a.wait_for(inputs.get(), 2)
            self.assertEqual(ev["data"]["target"], "panel2")
            self.assertEqual(ev["data"]["kind"], "mouse")
            # key input routes to the focused frame
            key = await c.call("org.lispm.lds", "input.dispatch", {
                "display": "d2", "event": {"kind": "key", "key": "a"}})
            self.assertEqual(key["target"], "frame1")
            self.assertEqual(key["frame"], "frame1")
            ev2 = await a.wait_for(inputs.get(), 2)
            self.assertEqual(ev2["data"]["target"], "frame1")
            # stale epoch input is rejected
            with self.assertRaises(IPCError) as ctx:
                await c.call("org.lispm.lds", "input.dispatch", {
                    "display": "d2", "epoch": 0,
                    "event": {"kind": "key", "key": "a"}})
            self.assertEqual(ctx.exception.code, STALE)
            # invalidation event and revision advance
            before = (await c.call("org.lispm.lds", "display.snapshot",
                                   {"display": "d2"}))["revision"]
            inv = await c.call("org.lispm.lds", "display.invalidate", {"display": "d2"})
            self.assertGreater(inv["revision"], before)
            iev = await a.wait_for(invalidations.get(), 2)
            self.assertEqual(iev["data"]["display"], "d2")
            # invalid operations are rejected without partial application
            with self.assertRaises(IPCError) as ctx:
                await c.call("org.lispm.lds", "display.update", {
                    "display": "d2", "surface": "frame1", "revision": fupd["revision"],
                    "ops": [{"op": "text", "x": 0, "y": 0, "text": "ok"},
                            {"op": "bogus"}]})
            self.assertEqual(ctx.exception.code, INVALID_REQUEST)
            snap2 = await c.call("org.lispm.lds", "display.snapshot", {"display": "d2"})
            self.assertEqual(snap2["revision"], inv["revision"])
            # surface limit is bounded
            for i in range(62):
                try:
                    await c.call("org.lispm.lds", "surface.create", {
                        "display": "d2", "id": "s%02d" % i, "kind": "panel",
                        "x": 0, "y": 0, "width": 8, "height": 16})
                except IPCError as err:
                    self.assertEqual(err.code, "saturated")
                    break
            else:
                self.fail("surface limit was not enforced")
        finally:
            await c.close()

    async def test_reconnect_resync_and_lds_restart_recovery(self):
        c = await self.stack.client("org.lispm.test.bridge")
        try:
            await c.subscribe(["lds.*", "service.*"])
            service_events = c.event_queue("service.*")
            frames = c.event_queue("lds.frame")
            await c.call("org.lispm.lds", "session.attach", attrs("bridge"))
            bpres = await c.call("org.lispm.lds", "frame.present", {
                "display": "bridge", "id": "main", "x": 0, "y": 0,
                "width": 80, "height": 32, "title": "Bridge", "focused": True})
            bupd = await c.call("org.lispm.lds", "display.update", {
                "display": "bridge", "surface": "main", "revision": bpres["revision"],
                "ops": [{"op": "text", "x": 0, "y": 0, "text": "State"}]})
            snap = await c.call("org.lispm.lds", "display.snapshot", {"display": "bridge"})
            # detach and resume the same display: epoch fencing and snapshot
            det = await c.call("org.lispm.lds", "session.detach", {"display": "bridge"})
            self.assertTrue(det["detached"])
            resumed = await c.call("org.lispm.lds", "session.attach",
                                   attrs("bridge", snapshot=True))
            self.assertTrue(resumed["resumed"])
            self.assertEqual(resumed["epoch"], 2)
            self.assertIn("snapshot", resumed)
            resumed_main = [s for s in resumed["snapshot"]["surfaces"]
                            if s["id"] == "main"][0]
            self.assertEqual(resumed_main["text"][0][:5], "State")
            with self.assertRaises(IPCError) as ctx:
                await c.call("org.lispm.lds", "display.update", {
                    "display": "bridge", "surface": "main", "revision": bupd["revision"],
                    "epoch": 1, "ops": [{"op": "text", "x": 0, "y": 0, "text": "stale"}]})
            self.assertEqual(ctx.exception.code, STALE)
            # IPC session resume after a transport drop
            session, epoch = c.session, c.epoch
            c.writer.transport.abort()
            await a.sleep(0.05)
            hello = await c.reconnect(attempts=6)
            self.assertTrue(hello["resumed"])
            self.assertEqual(c.session, session)
            self.assertEqual(c.epoch, epoch + 1)
            listing = await c.call("org.lispm.lds", "surface.list", {"display": "bridge"})
            self.assertIn("main", [s["id"] for s in listing["surfaces"]])
            sync = await c.sync()
            self.assertIn("lds.*", sync["subscriptions"])
            self.assertIn("service.*", sync["subscriptions"])
            # restart the LDS process and restore the display from its snapshot
            await self.stack.stop_lds()
            deadline = time.monotonic() + 5
            while time.monotonic() < deadline:
                try:
                    res = await c.discover("org.lispm.lds")
                    if not res["services"]:
                        break
                except IPCError:
                    break
                await a.sleep(0.05)
            await self.stack.start_lds()
            fresh = await c.call("org.lispm.lds", "session.attach", attrs("bridge"))
            self.assertFalse(fresh["resumed"])
            restored = await c.call("org.lispm.lds", "display.restore", {
                "display": "bridge", "snapshot": snap})
            self.assertEqual(restored["surfaces"], len(snap["surfaces"]))
            snap2 = await c.call("org.lispm.lds", "display.snapshot", {"display": "bridge"})
            main = [s for s in snap2["surfaces"] if s["id"] == "main"][0]
            self.assertEqual(main["text"][0][:5], "State")
            upd = await c.call("org.lispm.lds", "display.update", {
                "display": "bridge", "surface": "main", "revision": main["revision"],
                "ops": [{"op": "text", "x": 0, "y": 1, "text": "Recovered"}]})
            self.assertGreater(upd["revision"], main["revision"])
            await c.call("org.lispm.lds", "display.redisplay", {"display": "bridge"})
            frame = await a.wait_for(frames.get(), 2)
            self.assertIn("Recovered", frame["data"]["text"][1])
        finally:
            await c.close()


if __name__ == "__main__":
    unittest.main(verbosity=2)
