# SPDX-License-Identifier: AGPL-3.0-or-later
"""Asynchronous client for the LispM Unified IPC broker.

No call blocks the caller's event loop.  All I/O is asyncio streams; a
request returns a future resolved by its correlated response.
"""
from __future__ import annotations

import asyncio as a
import collections
import itertools
import json
import socket
import sys
import time
from pathlib import Path

HERE = Path(__file__).resolve().parent
if str(HERE) not in sys.path:
    sys.path.insert(0, str(HERE))

import protocol as P  # noqa: E402


class IPCError(Exception):
    """Structured error returned by the broker or a peer service."""

    def __init__(self, code, message, retryable=False, detail=None):
        super().__init__("%s: %s" % (code, message))
        self.code = code
        self.message = message
        self.retryable = retryable
        self.detail = detail

    @classmethod
    def from_event(cls, error):
        return cls(error.get("code", P.FAILED), error.get("message", "IPC error"),
                   bool(error.get("retryable", False)), error.get("detail"))


class IPCClient:
    def __init__(self, socket_path, client="org.lispm.client", role="client",
                 protocol_version=P.PROTOCOL_VERSION, metadata=None,
                 line_limit=P.MAX_LINE, auto_reconnect=False,
                 reconnect_attempts=6):
        self.endpoint_factory = socket_path if callable(socket_path) else None
        self.socket_path = str(socket_path)
        self.client = client
        self.role = role
        self.protocol_version = protocol_version
        self.metadata = metadata or {}
        self.line_limit = line_limit
        self.auto_reconnect = auto_reconnect
        self.reconnect_attempts = reconnect_attempts
        self.reader = None
        self.writer = None
        self.reader_task = None
        self.session = None
        self.epoch = None
        self.hello_result = None
        self.state = "disconnected"
        self.rmr_epoch = 0
        self._ids = itertools.count(1)
        self._pending = {}
        self._callbacks = collections.defaultdict(list)
        self._events = collections.defaultdict(list)
        self._all_events = a.Queue(maxsize=256)
        self._closed = False
        self._connected = a.Event()

    # -- connection -------------------------------------------------------
    async def connect(self, session=None, timeout=5.0):
        self._closed = False
        # Private inherited endpoints work without a filesystem listener.
        if self.endpoint_factory:
            peer = await a.wait_for(self.endpoint_factory(), timeout)
            endpoint = a.open_unix_connection(sock=peer, limit=self.line_limit)
        elif self.socket_path.startswith("fd:"):
            fd = int(self.socket_path[3:])
            self.socket_path = "fd:-1"  # single use, never reuse a recycled fd
            if fd < 3:
                raise ValueError("invalid inherited IPC descriptor")
            endpoint = a.open_unix_connection(sock=socket.socket(fileno=fd),
                                              limit=self.line_limit)
        else:
            endpoint = a.open_unix_connection(self.socket_path, limit=self.line_limit)
        self.reader, self.writer = await a.wait_for(endpoint, timeout)
        self.reader_task = a.create_task(self._read_loop())
        params = {"client": self.client, "protocol": [self.protocol_version],
                  "role": self.role, "metadata": self.metadata}
        if session:
            params["session"] = session
        try:
            result = await self._request("hello", params, timeout=timeout, with_session=False)
        except Exception:
            await self.close()
            raise
        self._apply_hello(result)
        self._connected.set()
        return result

    def _apply_hello(self, result):
        self.session = result["session"]
        self.epoch = result["epoch"]
        self.state = result.get("state", self.state)
        self.rmr_epoch = result.get("rmr_epoch", self.rmr_epoch)
        self.hello_result = result

    async def reconnect(self, attempts=None, base_delay=0.1):
        """Reconnect and resume the same session.  Returns the hello result."""
        sid = self.session
        attempts = self.reconnect_attempts if attempts is None else attempts
        last = None
        for attempt in range(attempts):
            try:
                await self._drop_transport()
                return await self.connect(session=sid)
            except (OSError, ConnectionError, a.TimeoutError, IPCError) as err:
                last = err
                await a.sleep(min(2.0, base_delay * (2 ** attempt)))
        if last is not None:
            raise last
        raise IPCError(P.DISCONNECTED, "Reconnect failed")

    async def close(self):
        self._closed = True
        self._connected.clear()
        await self._drop_transport()
        self._fail_pending(IPCError(P.DISCONNECTED, "Client closed"))

    async def _drop_transport(self):
        task, self.reader_task = self.reader_task, None
        writer, self.writer = self.writer, None
        reader, self.reader = self.reader, None
        if writer is not None:
            try:
                writer.close()
                await a.wait_for(writer.wait_closed(), 1)
            except Exception:
                pass
        if task is not None:
            task.cancel()
            await a.gather(task, return_exceptions=True)
        if reader is not None:
            pass

    async def _read_loop(self):
        reader = self.reader
        try:
            while True:
                line = await reader.readline()
                if not line:
                    break
                try:
                    row = P.loads(line.decode("utf-8"))
                except (ValueError, UnicodeDecodeError, RecursionError):
                    continue
                self._handle(row)
        except (a.CancelledError,):
            return
        except (OSError, ConnectionError, ValueError):
            pass
        if not self._closed and reader is self.reader:
            if self.writer:
                self.writer.close()
            self.state = "disconnected"
            self._connected.clear()
            self._fail_pending(IPCError(P.DISCONNECTED, "Broker disconnected, outcome unknown",
                                        retryable=False))

    def _handle(self, row):
        if row.get("v") is None:
            return  # legacy router state/stats line: v1 clients ignore it
        if "event" in row:
            if row.get("v") == self.protocol_version:
                self._dispatch_event(row)
            return
        rid = row.get("id")
        # A response to our own pending request is accepted even when the
        # broker answered a protocol-version error with its own version.
        pending = self._pending.pop(rid, None)
        if pending is None:
            return
        fut, op, target = pending
        if fut.done():
            return
        if row.get("ok"):
            fut.set_result(row.get("result"))
        else:
            fut.set_exception(IPCError.from_event(row.get("error") or {}))

    def _dispatch_event(self, row):
        name = row.get("event")
        topic = row.get("topic", name)
        data = row.get("data", {})
        if name == "rmr.state":
            self.state = data.get("state", self.state)
            self.rmr_epoch = data.get("epoch", self.rmr_epoch)
        keys = [k for k in self._callbacks
                if P.topic_matches(k, name) or (topic and P.topic_matches(k, topic))]
        for key in keys:
            for cb in list(self._callbacks.get(key, [])):
                self._invoke(cb, data, row)
        for pattern, queues in list(self._events.items()):
            if not (P.topic_matches(pattern, name)
                    or (topic and P.topic_matches(pattern, topic))):
                continue
            for q in list(queues):
                try:
                    q.put_nowait(row)
                except a.QueueFull:
                    pass
        try:
            self._all_events.put_nowait(row)
        except a.QueueFull:
            pass

    def _invoke(self, cb, data, row):
        try:
            res = cb(data, row)
            if a.iscoroutine(res):
                a.create_task(res)
        except Exception as exc:  # callback errors must not kill the reader
            print("IPC callback error:", repr(exc), file=sys.stderr)

    # -- requests ---------------------------------------------------------
    def submit(self, op, params=None, with_session=True):
        """Send a request and return (id, future) without awaiting it."""
        if self.writer is None or self.writer.is_closing() or self._closed:
            raise IPCError(P.DISCONNECTED, "Not connected to the IPC broker",
                           retryable=True)
        rid = next(self._ids)
        msg = {"v": self.protocol_version, "id": rid, "op": op,
               "params": params or {}}
        if with_session and self.session is not None:
            msg["session"] = self.session
            msg["epoch"] = self.epoch
        fut = a.get_running_loop().create_future()
        wire = (P.dumps(msg) + "\n").encode("utf-8")
        if len(wire) > self.line_limit:
            raise IPCError(P.INVALID_REQUEST, "Frame too large")
        if len(self._pending) >= P.OUT_QUEUE_LIMIT or self.writer.transport.get_write_buffer_size() > self.line_limit:
            raise IPCError(P.BACKPRESSURE, "Client queue full")
        self.writer.write(wire)
        self._pending[rid] = (fut, op, params)
        return rid, fut

    def start_call(self, to, method, params=None, timeout_ms=P.DEFAULT_TIMEOUT_MS):
        if not 1 <= timeout_ms <= P.MAX_TIMEOUT_MS:
            raise IPCError(P.INVALID_REQUEST, "timeout_ms out of range")
        return self.submit("call", {
            "to": to, "method": method, "params": params or {},
            "timeout_ms": timeout_ms})

    async def _request(self, op, params=None, timeout=30.0, with_session=True):
        rid, fut = self.submit(op, params, with_session=with_session)
        try:
            try:
                await a.wait_for(self.writer.drain(), 2)
            except (OSError, ConnectionError) as err:
                self._pending.pop(rid, None)
                raise IPCError(P.DISCONNECTED, str(err), retryable=True)
            return await a.wait_for(fut, timeout)
        except a.TimeoutError:
            self._pending.pop(rid, None)
            raise IPCError(P.TIMEOUT, "IPC request timed out", retryable=True)
        finally:
            self._pending.pop(rid, None)

    async def ping(self, timeout=5.0):
        return await self._request("ping", timeout=timeout)

    async def discover(self, name=None, version=None):
        params = {}
        if name is not None:
            params["name"] = name
        if version is not None:
            params["version"] = version
        return await self._request("discover", params)

    async def register(self, name, methods, metadata=None, version=1):
        return await self._request("register", {
            "name": name, "version": version, "methods": list(methods),
            "metadata": metadata or {}})

    async def unregister(self, name):
        return await self._request("unregister", {"name": name})

    async def call(self, to, method, params=None, timeout_ms=P.DEFAULT_TIMEOUT_MS):
        rid, fut = self.start_call(to, method, params, timeout_ms)
        try:
            try:
                await a.wait_for(self.writer.drain(), 2)
            except (OSError, ConnectionError) as err:
                self._pending.pop(rid, None)
                raise IPCError(P.DISCONNECTED, str(err), retryable=True)
            return await a.wait_for(fut, timeout_ms / 1000.0 + 2.0)
        except a.TimeoutError:
            self._pending.pop(rid, None)
            raise IPCError(P.TIMEOUT, "IPC call timed out, outcome unknown", retryable=False)
        finally:
            self._pending.pop(rid, None)

    async def cancel(self, target_id):
        return await self._request("cancel", {"id": target_id})

    async def publish(self, topic, data):
        return await self._request("publish", {"topic": topic, "data": data})

    async def subscribe(self, topics):
        if isinstance(topics, str):
            topics = [topics]
        return await self._request("subscribe", {"topics": list(topics)})

    async def unsubscribe(self, topics):
        if isinstance(topics, str):
            topics = [topics]
        return await self._request("unsubscribe", {"topics": list(topics)})

    async def sync(self):
        return await self._request("sync")

    async def stats(self):
        return await self._request("stats")

    async def reply(self, fid, result=None, error=None):
        msg = {"v": self.protocol_version, "id": fid, "op": "reply"}
        if error is not None:
            msg["ok"] = False
            msg["error"] = error
        else:
            msg["ok"] = True
            msg["result"] = result
        if self.writer is None or self.writer.is_closing():
            raise IPCError(P.DISCONNECTED, "Not connected", retryable=True)
        self.writer.write((P.dumps(msg) + "\n").encode("utf-8"))
        await self.writer.drain()

    # -- events -----------------------------------------------------------
    def on_event(self, pattern, callback):
        self._callbacks[pattern].append(callback)

    def off_event(self, pattern, callback=None):
        if callback is None:
            self._callbacks.pop(pattern, None)
        else:
            self._callbacks[pattern] = [cb for cb in self._callbacks.get(pattern, [])
                                        if cb is not callback]

    def event_queue(self, pattern="*", maxsize=256):
        q = a.Queue(maxsize=maxsize)
        self._events[pattern].append(q)
        return q

    async def next_event(self, pattern="*", timeout=5.0, predicate=None):
        q = self.event_queue(pattern)
        try:
            deadline = time.monotonic() + timeout
            while True:
                remaining = deadline - time.monotonic()
                if remaining <= 0:
                    raise a.TimeoutError()
                row = await a.wait_for(q.get(), remaining)
                if predicate is None or predicate(row):
                    return row
        finally:
            self._events[pattern] = [x for x in self._events[pattern] if x is not q]

    def _fail_pending(self, err):
        for rid, (fut, op, params) in list(self._pending.items()):
            self._pending.pop(rid, None)
            if not fut.done():
                fut.set_exception(err)


async def _cli(argv):
    """Small command-line client: python3 client.py SOCKET call SERVICE METHOD JSON"""
    if len(argv) < 3:
        print("usage: client.py SOCKET call SERVICE METHOD [JSON] | services | sync | stats",
              file=sys.stderr)
        return 2
    path, command = argv[0], argv[1]
    client = IPCClient(path, client="org.lispm.cli")
    await client.connect()
    try:
        if command == "call":
            if len(argv) < 4:
                print("call needs SERVICE METHOD [JSON]", file=sys.stderr)
                return 2
            params = json.loads(argv[4]) if len(argv) > 4 else {}
            result = await client.call(argv[2], argv[3], params)
        elif command == "services":
            result = await client.discover()
        elif command == "sync":
            result = await client.sync()
        elif command == "stats":
            result = await client.stats()
        else:
            print("unknown command", file=sys.stderr)
            return 2
        print(json.dumps(result, indent=2))
        return 0
    except IPCError as err:
        print(json.dumps({"error": err.code, "message": err.message,
                          "retryable": err.retryable, "detail": err.detail}))
        return 1
    finally:
        await client.close()


if __name__ == "__main__":
    a.run(_cli(sys.argv[1:]))
