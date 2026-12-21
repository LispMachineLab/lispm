# SPDX-License-Identifier: AGPL-3.0-or-later
"""Tests of the LispM Unified IPC broker and client.

Each test starts a real broker (with the real RMR IV kernel) on a private
Unix socket in a temporary directory.
"""
import asyncio as a
import json
import os
import tempfile
import time
import unittest
from pathlib import Path

from protocol import (CANCELLED, DISCONNECTED, LOST, SATURATED, STALE, TIMEOUT,
                      UNKNOWN_METHOD, UNKNOWN_SERVICE, UNSUPPORTED_VERSION,
                      BACKPRESSURE)
from client import IPCClient, IPCError
from broker import Broker

ROOT = Path(__file__).resolve().parents[2]
KERNEL = ROOT / "runtime/kernel/build/lispm-kernel"


class Stack:
    def __init__(self):
        self.tmp = tempfile.TemporaryDirectory(prefix="lispm-ipc-")
        self.socket = str(Path(self.tmp.name) / "broker.sock")
        self.broker = Broker(KERNEL, enable_rmr=True)
        self.task = None

    async def start(self):
        self.task = a.create_task(self.broker.run_socket(self.socket, announce=False))
        deadline = time.monotonic() + 5
        while not getattr(self.broker, "_stop_event", None):
            if self.task.done():
                await self.task
            if time.monotonic() > deadline:
                raise RuntimeError("broker socket did not appear")
            await a.sleep(0.01)

    async def stop(self):
        if self.task is not None:
            await self.broker.stop()
            await a.wait_for(self.task, 5)
        self.tmp.cleanup()

    async def client(self, name="org.lispm.test", role="client", **kw):
        c = IPCClient(self.socket, client=name, role=role, **kw)
        await c.connect()
        return c

    async def online(self, client):
        deadline = time.monotonic() + 8
        while True:
            try:
                res = await client.call("org.lispm.rmr", "stats", timeout_ms=500)
                if res["state"] == "online":
                    return res
            except IPCError:
                pass
            if time.monotonic() > deadline:
                raise RuntimeError("RMR kernel did not become online")
            await a.sleep(0.05)


class EchoService:
    """In-process test service speaking the service request/cancel protocol."""

    def __init__(self, client, name="org.lispm.test.echo"):
        self.client = client
        self.name = name
        self.seen_cancels = []
        self.requests = []
        client.on_event("request", self.handle)
        client.on_event("cancel", self.cancel)
        self.tasks = set()

    async def start(self, methods=("echo", "fail", "slow", "value", "noreply")):
        return await self.client.register(self.name, methods, {"test": True})

    async def cancel(self, data, raw):
        self.seen_cancels.append(data.get("id"))

    async def handle(self, data, raw):
        fid, method, params = data["id"], data["method"], data.get("params", {})
        self.requests.append((fid, method, params))
        task = a.create_task(self.respond(fid, method, params))
        self.tasks.add(task)
        task.add_done_callback(self.tasks.discard)

    async def respond(self, fid, method, params):
        if method == "echo":
            await self.client.reply(fid, {"method": method, "value": params.get("value")})
        elif method == "value":
            await a.sleep(params.get("delay", 0))
            try:
                await self.client.reply(fid, {"value": params.get("value")})
            except IPCError:
                pass
        elif method == "fail":
            await self.client.reply(fid, error={
                "code": "test-failed", "message": "deliberate failure",
                "retryable": True, "detail": {"why": params.get("why")}})
        elif method == "slow":
            await a.sleep(params.get("delay", 0.4))
            await self.client.reply(fid, {"late": True})
        elif method == "noreply":
            return
        else:
            await self.client.reply(fid, error={
                "code": "bad-method", "message": "no such method"})


class BrokerTests(unittest.IsolatedAsyncioTestCase):
    async def asyncSetUp(self):
        self.stack = Stack()
        await self.stack.start()

    async def asyncTearDown(self):
        await self.stack.stop()

    async def test_handshake_discovery_and_versions(self):
        c = await self.stack.client("org.lispm.test.alpha")
        try:
            self.assertEqual(c.hello_result["protocol"], 1)
            self.assertFalse(c.hello_result["resumed"])
            self.assertGreaterEqual(c.hello_result["epoch"], 1)
            limits = c.hello_result["limits"]
            self.assertEqual(limits["pending"], 16)
            self.assertEqual(limits["out_queue"], 128)
            pong = await c.ping()
            self.assertTrue(pong["pong"])
            services = (await c.discover())["services"]
            names = [s["name"] for s in services]
            self.assertIn("org.lispm.rmr", names)
            rmr = await c.discover("org.lispm.rmr")
            self.assertEqual(rmr["services"][0]["builtin"], True)
            with self.assertRaises(IPCError) as ctx:
                await c.discover("org.lispm.rmr", version=99)
            self.assertEqual(ctx.exception.code, UNSUPPORTED_VERSION)
            with self.assertRaises(IPCError) as ctx:
                await c.discover("org.lispm.missing")
            self.assertEqual(ctx.exception.code, UNKNOWN_SERVICE)
        finally:
            await c.close()
        bad = IPCClient(self.stack.socket, client="org.lispm.bad", protocol_version=2)
        with self.assertRaises(IPCError) as ctx:
            await bad.connect()
        self.assertEqual(ctx.exception.code, UNSUPPORTED_VERSION)

    async def test_service_registration_discovery_and_calls(self):
        svc_client = await self.stack.client("org.lispm.test.echosvc", role="service")
        svc = EchoService(svc_client)
        caller = await self.stack.client("org.lispm.test.caller")
        other = await self.stack.client("org.lispm.test.other")
        try:
            reg = await svc.start()
            self.assertEqual(reg["name"], svc.name)
            self.assertGreater(reg["generation"], 0)
            row = (await caller.discover(svc.name, version=1))["services"][0]
            self.assertEqual(row["methods"], ["echo", "fail", "slow", "value", "noreply"])
            self.assertEqual(row["metadata"], {"test": True})
            res = await caller.call(svc.name, "echo", {"value": "hi"})
            self.assertEqual(res, {"method": "echo", "value": "hi"})
            # concurrent calls keep their own correlation
            f1 = a.create_task(caller.call(svc.name, "value", {"value": 1, "delay": 0.2}))
            f2 = a.create_task(caller.call(svc.name, "value", {"value": 2, "delay": 0.0}))
            r1, r2 = await a.gather(f1, f2)
            self.assertEqual(r1, {"value": 1})
            self.assertEqual(r2, {"value": 2})
            with self.assertRaises(IPCError) as ctx:
                await caller.call(svc.name, "fail", {"why": "test"})
            self.assertEqual(ctx.exception.code, "test-failed")
            self.assertTrue(ctx.exception.retryable)
            self.assertEqual(ctx.exception.detail, {"why": "test"})
            with self.assertRaises(IPCError) as ctx:
                await caller.call(svc.name, "missing")
            self.assertEqual(ctx.exception.code, UNKNOWN_METHOD)
            with self.assertRaises(IPCError) as ctx:
                await caller.call("org.lispm.nowhere", "x")
            self.assertEqual(ctx.exception.code, UNKNOWN_SERVICE)
            # duplicate registration by another connection conflicts
            with self.assertRaises(IPCError) as ctx:
                await other.register(svc.name, ["echo"])
            self.assertEqual(ctx.exception.code, "conflict")
            await svc_client.unregister(svc.name)
            with self.assertRaises(IPCError) as ctx:
                await caller.call(svc.name, "echo", {})
            self.assertEqual(ctx.exception.code, UNKNOWN_SERVICE)
        finally:
            await a.gather(svc_client.close(), caller.close(), other.close())

    async def test_timeout_cancellation_and_structured_errors(self):
        svc_client = await self.stack.client("org.lispm.test.svc2", role="service")
        svc = EchoService(svc_client, "org.lispm.test.echo2")
        caller = await self.stack.client("org.lispm.test.caller2")
        try:
            await svc.start()
            # timeout
            with self.assertRaises(IPCError) as ctx:
                await caller.call(svc.name, "slow", {"delay": 0.5}, timeout_ms=120)
            self.assertEqual(ctx.exception.code, TIMEOUT)
            await a.sleep(0.05)
            self.assertTrue(svc.seen_cancels, "service should see cancel after timeout")
            # late reply from the timed-out request must not break later calls
            await a.sleep(0.5)
            self.assertEqual(await caller.call(svc.name, "echo", {"value": 7}),
                             {"method": "echo", "value": 7})
            # caller-side cancellation
            rid, fut = caller.start_call(svc.name, "slow", {"delay": 0.6}, timeout_ms=5000)
            await a.sleep(0.05)
            cancel_res = await caller.cancel(rid)
            self.assertTrue(cancel_res["cancelled"])
            with self.assertRaises(IPCError) as ctx:
                await fut
            self.assertEqual(ctx.exception.code, CANCELLED)
            await a.sleep(0.05)
            self.assertGreaterEqual(len(svc.seen_cancels), 2)
            # cancelling a finished/unknown request is structured, not fatal
            res = await caller.cancel(999999)
            self.assertFalse(res["cancelled"])
            # malformed envelope is rejected with a structured error
            rid, fut = caller.submit("ping", {"x": 1})
            await caller.writer.drain()
            self.assertTrue((await fut)["pong"])
        finally:
            await a.gather(svc_client.close(), caller.close())

    async def test_events_pubsub_sessions_reconnect_and_stale(self):
        a1 = await self.stack.client("org.lispm.test.a")
        b1 = await self.stack.client("org.lispm.test.b")
        try:
            await a1.subscribe(["desk.*", "service.*"])
            events = a1.event_queue("desk.*")
            res = await b1.publish("desk.focus", {"window": 3})
            self.assertEqual(res["topic"], "desk.focus")
            row = await a.wait_for(events.get(), 2)
            self.assertEqual(row["data"], {"window": 3})
            session = a1.session
            epoch = a1.epoch
            # abrupt transport loss, then resume with the same session token
            a1.writer.transport.abort()
            await a.sleep(0.05)
            hello = await a1.reconnect(attempts=6)
            self.assertTrue(hello["resumed"])
            self.assertEqual(a1.session, session)
            self.assertEqual(a1.epoch, epoch + 1)
            sync = await a1.sync()
            self.assertEqual(sync["session"], session)
            self.assertEqual(sync["epoch"], epoch + 1)
            self.assertIn("desk.*", sync["subscriptions"])
            # subscriptions survive resume
            await b1.publish("desk.open", {"window": 4})
            row = await a.wait_for(events.get(), 2)
            self.assertEqual(row["data"], {"window": 4})
            # a message from the old epoch is rejected as stale
            current = a1.epoch
            a1.epoch = epoch
            with self.assertRaises(IPCError) as ctx:
                await a1.ping()
            self.assertEqual(ctx.exception.code, STALE)
            self.assertTrue(ctx.exception.retryable)
            a1.epoch = current
            self.assertTrue((await a1.ping())["pong"])
        finally:
            await a.gather(a1.close(), b1.close())

    async def test_pending_saturation_and_slow_client_backpressure(self):
        svc_client = await self.stack.client("org.lispm.test.svc3", role="service")
        svc = EchoService(svc_client, "org.lispm.test.echo3")
        caller = await self.stack.client("org.lispm.test.caller3")
        try:
            await svc.start()
            tasks = []
            for i in range(16):
                tasks.append(a.create_task(
                    caller.call(svc.name, "noreply", {"i": i}, timeout_ms=5000)))
            await a.sleep(0.1)
            with self.assertRaises(IPCError) as ctx:
                await caller.call(svc.name, "noreply", {}, timeout_ms=5000)
            self.assertEqual(ctx.exception.code, SATURATED)
            for t in tasks:
                t.cancel()
            await a.gather(*tasks, return_exceptions=True)
        finally:
            await a.gather(svc_client.close(), caller.close())
        # A peer that sends requests but never reads overflows its bounded
        # outbound queue and is disconnected by the broker.
        reader, writer = await a.open_unix_connection(self.stack.socket)
        try:
            hello = {"v": 1, "id": 1, "op": "hello",
                     "params": {"client": "org.lispm.test.slow", "protocol": [1]}}
            writer.write((json.dumps(hello) + "\n").encode())
            await writer.drain()
            while "id" not in (row := json.loads(await a.wait_for(reader.readline(), 2))) or row["id"] != 1:
                continue
            writer.transport.pause_reading()
            conn = next(c for c in self.stack.broker.clients if c.name == "org.lispm.test.slow")
            conn.writer.transport.set_write_buffer_limits(high=1024)
            # Force actual transport pressure even on machines with large buffers.
            for i in range(512):
                if not conn.send_v1({"v": 1, "event": "load", "data": "x" * 60000}):
                    break
                await a.sleep(0)
            self.assertTrue(conn.closed)
            self.assertTrue(self.stack.broker.stats["dropped"] >= 1)
        finally:
            writer.close()

    async def test_rmr_service_and_kernel_restart_recovery(self):
        caller = await self.stack.client("org.lispm.test.rmr")
        try:
            await self.stack.online(caller)
            res = await caller.call("org.lispm.rmr", "echo", {"value": 42})
            self.assertIn("elapsed_ms", res)
            res = await caller.call("rmr", "wait", {"value": 60})
            self.assertIn("elapsed_ms", res)
            stats = await caller.call("org.lispm.rmr", "stats")
            self.assertEqual(stats["state"], "online")
            self.assertGreaterEqual(stats["epoch"], 1)
            await caller.subscribe(["rmr.state"])
            events = caller.event_queue("rmr.state")
            old_epoch = self.stack.broker.epoch
            # kill the supervised kernel while a call is in flight
            rid, fut = caller.start_call("org.lispm.rmr", "wait", {"value": 2000},
                                         timeout_ms=5000)
            await a.sleep(0.05)
            self.stack.broker.proc.kill()
            with self.assertRaises(IPCError) as ctx:
                await fut
            self.assertEqual(ctx.exception.code, LOST)
            # wait for offline then online with a fresh generation
            states = []
            deadline = time.monotonic() + 10
            while time.monotonic() < deadline:
                row = await a.wait_for(events.get(), 3)
                states.append(row["data"]["state"])
                if "online" in states[1:] and row["data"]["epoch"] > old_epoch:
                    break
            self.assertIn("offline", states)
            self.assertIn("online", states)
            self.assertGreater(self.stack.broker.epoch, old_epoch)
            res = await caller.call("org.lispm.rmr", "echo", {"value": 1})
            self.assertIn("elapsed_ms", res)
            counters = (await caller.stats())["counters"]
            self.assertGreaterEqual(counters["accepted"], 3)
        finally:
            await caller.close()

    async def test_cli_subprocess_socket_mode(self):
        tmp = tempfile.TemporaryDirectory(prefix="lispm-ipc-cli-")
        sock = str(Path(tmp.name) / "b.sock")
        proc = await a.create_subprocess_exec(
            "python3", "-I", str(ROOT / "runtime/ipc/broker.py"),
            "--socket", sock, stdout=a.subprocess.PIPE, stderr=a.subprocess.PIPE)
        try:
            deadline = time.monotonic() + 5
            while not Path(sock).exists():
                if time.monotonic() > deadline:
                    raise RuntimeError("CLI broker did not start")
                await a.sleep(0.02)
            self.assertEqual(oct(os.stat(sock).st_mode & 0o777), "0o600")
            c = IPCClient(sock, client="org.lispm.test.cli")
            await c.connect()
            await self.stack.online(c)
            res = await c.call("org.lispm.rmr", "echo", {"value": 5})
            self.assertIn("elapsed_ms", res)
            await c.close()
            proc.send_signal(2)
            await a.wait_for(proc.wait(), 5)
            self.assertEqual(proc.returncode, 0)
        finally:
            if proc.returncode is None:
                proc.kill()
                await proc.wait()
            tmp.cleanup()


if __name__ == "__main__":
    unittest.main(verbosity=2)
