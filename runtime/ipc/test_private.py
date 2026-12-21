# SPDX-License-Identifier: AGPL-3.0-or-later
"""Run existing service assertions on real socketpairs and child processes."""
import asyncio as a
import sys
from pathlib import Path
import unittest

root = Path(__file__).resolve().parents[2]
sys.path[:0] = [str(root / "runtime" / p) for p in ("ipc", "desktop", "lds")]
import test_desktop
import test_lds
import test_ipc
from private import PrivateSession


class Inherited:
    async def asyncSetUp(self):
        stack = self.stack = self.source.Stack()
        hub = PrivateSession(stack.broker)
        self.addCleanup(stack.tmp.cleanup)
        self.addAsyncCleanup(hub.close)
        await hub.start()

        async def client(name="org.lispm.test", role="client", **kw):
            return await hub.client(name, role=role, **kw)
        stack.client = client
        if self.source is test_desktop:
            stack.start_desktop = lambda: hub.launch("desktop", stack.state)
            stack.stop_desktop = lambda: hub.terminate("desktop")
            await stack.start_desktop()
        if self.source is test_lds:
            stack.start_lds = lambda: hub.launch("lds")
            stack.stop_lds = lambda: hub.terminate("lds")
            await stack.start_lds()

    async def asyncTearDown(self):
        pass  # async cleanups also run after a failed startup


class Desktop(Inherited, test_desktop.DesktopTests):
    source = test_desktop


class Display(Inherited, test_lds.LDSServiceTests):
    source = test_lds

    async def test_resize_then_redisplay(self):
        c = await self.stack.client()
        self.addAsyncCleanup(c.close)
        async def call(method, **args):
            return await c.call("org.lispm.lds", method, dict(display="fixture", **args))
        await call("session.attach", width=64, height=32)
        await call("frame.present", id="main", width=64, height=32)
        await call("display.redisplay")
        await call("session.attach", width=160, height=64)
        frame = await call("frame.present", id="main", width=160, height=64)
        await call("display.update", surface="main", revision=frame["revision"], ops=[
            {"op": "text", "x": 19, "y": 3, "text": "X"}])
        await call("display.redisplay")
        snap = await call("display.snapshot")
        main = next(s for s in snap["surfaces"] if s["id"] == "main")
        self.assertEqual(main["text"][3][19], "X")
        with self.assertRaises(test_lds.IPCError):
            await call("frame.present", id="main", width=8192, height=8192)
        await call("display.redisplay")



class IPC(Inherited, unittest.IsolatedAsyncioTestCase):
    source = test_ipc
    test_resume = test_ipc.BrokerTests.test_events_pubsub_sessions_reconnect_and_stale
    test_restart = test_ipc.BrokerTests.test_rmr_service_and_kernel_restart_recovery
    test_cancel = test_ipc.BrokerTests.test_timeout_cancellation_and_structured_errors
    test_service = test_ipc.BrokerTests.test_service_registration_discovery_and_calls


if __name__ == "__main__":
    unittest.main(verbosity=2)
