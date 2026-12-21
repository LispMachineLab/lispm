# SPDX-License-Identifier: AGPL-3.0-or-later
"""Point-to-point transport for a private LispM session, without a listener."""
import asyncio as a
import os
from pathlib import Path
import socket
import sys

from broker import Broker, Connection
import uuid, re
from client import IPCClient
import protocol as P

ROOT = Path(__file__).resolve().parents[2]


class PrivateSession:
    def __init__(self, broker=None):
        self.broker = broker or Broker(enable_rmr=False)
        self.tasks = set()
        self.children = {}

    def track(self, coroutine):
        task = a.create_task(coroutine)
        self.tasks.add(task)
        task.add_done_callback(self.tasks.discard)

    async def start(self):
        self.track(self.broker.reap_sessions())
        if self.broker.enable_rmr:
            self.track(self.broker.supervise())

    async def endpoint(self, identity=None, worker=None):
        left, right = socket.socketpair()
        try:
            r, w = await a.open_unix_connection(sock=left, limit=P.MAX_LINE)
            if identity:
                conn = Connection(self.broker, identity[0], identity[0], r, w)
                conn.identity = identity
                conn.worker = worker
                self.track(self.broker.serve_connection(conn))
            else:
                self.track(self.broker.serve_socket_client(r, w))
            return right
        except BaseException:
            left.close()
            right.close()
            raise

    async def application(self, name, grants, *, worker=None):
        """Only the trusted launcher calls this factory. Never infer grants from hello."""
        if not P.valid_name(name) or not re.fullmatch(r"[a-z][a-z0-9.-]{1,99}",name):
            raise ValueError("application identifier")
        identity = (name,uuid.uuid4().hex,frozenset(grants))
        client = IPCClient(lambda: self.endpoint(identity, worker), client=name)
        await client.connect()
        return client

    async def client(self, name="org.lispm.emacs", **kwargs):
        client = IPCClient(self.endpoint, client=name, **kwargs)
        await client.connect()
        return client

    async def launch(self, kind, state=None, *, retained=False):
        if kind in self.children:
            raise RuntimeError("service already started")
        if kind == "desktop":
            cmd = ["sbcl", "--non-interactive", "--no-sysinit", "--no-userinit",
                   "--load", str(ROOT / "runtime/desktop/desktop-service.lisp"), "--"]
            if state:
                cmd.extend(["--state-file", str(state)])
        elif kind == "lds":
            cmd = [sys.executable, "-IB", str(ROOT / "runtime/lds/lds.py")]
            if retained:
                cmd.append("--retained")
        else:
            raise ValueError(kind)
        env = os.environ.copy()
        # Never open a user's saved desktop as the private mirror.
        env.pop("LISPM_DESKTOP_STATE", None)
        with await self.endpoint() as peer:
            fd = peer.fileno()
            p = await a.create_subprocess_exec(
                *cmd, "--broker", "fd:%d" % fd, pass_fds=(fd,), env=env,
                stdin=a.subprocess.DEVNULL, stdout=a.subprocess.DEVNULL)
        self.children[kind] = p
        for _ in range(200):
            if p.returncode is not None:
                raise RuntimeError("%s exited (%d)" % (kind, p.returncode))
            if "org.lispm." + kind in self.broker.services:
                return p
            await a.sleep(.025)
        raise TimeoutError(kind)

    async def terminate(self, kind):
        p = self.children.pop(kind, None)
        if p and p.returncode is None:
            try:
                p.terminate()
                await a.wait_for(p.wait(), 2)
            except a.TimeoutError:
                p.kill()
                await p.wait()
            except ProcessLookupError:
                await p.wait()

    async def close(self):
        await a.gather(*(self.terminate(k) for k in list(self.children)))
        await self.broker.stop()
        tasks = list(self.tasks)
        for task in tasks:
            task.cancel()
        await a.gather(*tasks, return_exceptions=True)
