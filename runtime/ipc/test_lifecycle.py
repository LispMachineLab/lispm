# SPDX-License-Identifier: AGPL-3.0-or-later
"""Real filesystem endpoints only. Bind denial must fail this suite."""
import asyncio as a
from pathlib import Path
import tempfile
import unittest
from broker import Broker
from client import IPCClient


class Lifecycle(unittest.IsolatedAsyncioTestCase):
    async def asyncSetUp(self):
        tmp = tempfile.TemporaryDirectory(dir="/tmp")
        self.addCleanup(tmp.cleanup)
        self.path = Path(tmp.name) / "live.sock"

    async def listen(self):
        broker = Broker(enable_rmr=False)
        task = a.create_task(broker.run_socket(self.path, announce=False))
        async def stop():
            await broker.stop()
            await a.wait_for(task, 3)
        for _ in range(200):
            if task.done():
                await task
                self.fail("listener exited early")
            if getattr(broker, "_stop_event", None):
                self.addAsyncCleanup(stop)
                return stop
            await a.sleep(.01)
        task.cancel()
        self.fail("listener timed out")

    async def test_listener_reconnect_cleanup_rebind(self):
        stop = await self.listen()
        self.assertTrue(self.path.is_socket())
        self.assertEqual(self.path.stat().st_mode & 0o777, 0o600)
        with self.assertRaises(OSError):
            await a.wait_for(Broker(enable_rmr=False).run_socket(self.path, False), 2)
        client = IPCClient(str(self.path), client="org.lispm.lifecycle")
        self.addAsyncCleanup(client.close)
        await client.connect()
        self.assertTrue((await client.ping())["pong"])
        epoch = client.epoch
        client.writer.transport.abort()
        await a.sleep(.1)
        self.assertTrue((await client.reconnect())["resumed"])
        self.assertEqual(client.epoch, epoch + 1)
        self.assertTrue((await client.ping())["pong"])
        await client.close()
        await stop()
        self.assertFalse(self.path.exists())
        again = await self.listen()
        await again()
        self.assertFalse(self.path.exists())

    async def test_replaced_path_survives_stop(self):
        stop = await self.listen()
        self.path.unlink()
        self.path.write_text("replacement")
        await stop()
        self.assertEqual(self.path.read_text(), "replacement")


if __name__ == "__main__":
    unittest.main(verbosity=2)
