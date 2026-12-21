# SPDX-License-Identifier: AGPL-3.0-or-later
"""Launcher-owned session lifecycle; side effects are never retried by IPC."""
import asyncio as a
import json
import sys
import time
import uuid
from pathlib import Path

HERE = Path(__file__).resolve().parent
sys.path[:0] = [str(HERE.parent / "ipc")]
from client import IPCClient, IPCError

SERVICE = "org.lispm.session"
METHODS = ["status", "textedit.open", "editor.open", "shutdown"]


class Session:
    def __init__(self, root, spawn, peers):
        self.root, self.spawn, self.peers = root, spawn, peers
        self.open_textedit = False
        self.textedit_starts = []
        self.intent = None
        self.open_editor = False
        self.closed = False
        self.desktop_role = "desktop" if "desktop" in peers else "viewer"
        self.restarts = {role: [] for role in (self.desktop_role, "applications")}
        self.requested = None

    def status(self):
        return {"peers": {r: {"pid": p.pid if p else None, "exit": p.returncode if p else None}
                          for r, p in self.peers.items()},
                "shutdown": self.intent is not None}

    def command(self, method):
        if method == "status":
            return self.status()
        if method == "shutdown":
            if self.intent is None:
                self.intent = uuid.uuid4().hex
            return {"accepted": True}
        if method == "textedit.open" and self.intent is None and "textedit" in self.peers:
            now = time.monotonic()
            self.textedit_starts = [t for t in self.textedit_starts if now-t < 60]
            if len(self.textedit_starts) >= 3:
                return {"accepted": False}
            self.open_textedit = True
            return {"accepted": True}
        if method == "editor.open" and self.intent is None:
            self.open_editor = True
            return {"accepted": True}
        return {"accepted": False}

    async def step(self):
        if self.intent:
            # Ask one peer at a time; never force-kill a document owner.
            for role in ("editor", "textedit", "applications", self.desktop_role):
                if role not in self.peers:
                    continue
                if self.peers[role] is None or self.peers[role].returncode is not None:
                    continue
                path = self.root / ("shutdown-" + role)
                cancel = self.root / ("decline-" + role)
                if cancel.exists() and cancel.read_text() == self.intent:
                    for peer_role in self.peers:
                        (self.root / ("shutdown-" + peer_role)).unlink(missing_ok=True)
                    self.intent = self.requested = None
                    print("Shutdown declined; session remains active.", flush=True)
                    return
                if self.requested != role:
                    tmp = path.with_suffix(".new")
                    tmp.write_text(self.intent)
                    tmp.replace(path)
                    self.requested = role
                return
            self.closed = True
            return
        if self.open_textedit:
            self.open_textedit = False
            previous = self.peers["textedit"]
            if previous is None or previous.returncode is not None:
                self.textedit_starts.append(time.monotonic())
                (self.root / "shutdown-textedit").unlink(missing_ok=True)
                try:
                    self.peers["textedit"] = await self.spawn("textedit", False)
                except OSError as err:
                    print("TextEdit launch failed", err, file=sys.stderr)
        if self.open_editor:
            self.open_editor = False
            if self.peers["editor"] is None or self.peers["editor"].returncode is not None:
                (self.root / "shutdown-editor").unlink(missing_ok=True)
                try:
                    self.peers["editor"] = await self.spawn("editor", False)
                except OSError as err:
                    print("Editor start failed; session retained:", err, file=sys.stderr)
        for role, starts in self.restarts.items():
            peer = self.peers[role]
            if peer is not None and peer.returncode is None:
                continue
            now = time.monotonic()
            starts[:] = [t for t in starts if now-t < 60]
            # Viewer/app host are services, even after a clean window close.
            if len(starts) < 3 and (not starts or now-starts[-1] >= .5 * 2**len(starts)):
                starts.append(now)
                (self.root / ("shutdown-" + role)).unlink(missing_ok=True)
                try:
                    self.peers[role] = await self.spawn(role, True)
                except OSError as err:
                    print(role, "restart failed:", err, file=sys.stderr)

    async def register(self, endpoint):
        while not self.closed:
            client = None
            tasks = set()
            try:
                path = Path(endpoint.read_text())
                if path.parent != self.root or not path.name.endswith(".sock"):
                    raise ValueError("invalid session endpoint")
                client = IPCClient(path, client=SERVICE, role="service")
                await client.connect(timeout=2)

                def request(row, _):
                    if len(tasks) >= 16:
                        return
                    result = self.command(row["method"])
                    task = a.create_task(a.wait_for(client.reply(row["id"], result), 1))
                    tasks.add(task)
                    def done(f):
                        tasks.discard(f)
                        if not f.cancelled():
                            f.exception()
                    task.add_done_callback(done)
                client.on_event("request", request)
                await client.register(SERVICE, METHODS)
                await client.reader_task
            except (OSError, IPCError, a.TimeoutError, ValueError):
                pass
            finally:
                for task in list(tasks):
                    task.cancel()
                await a.gather(*tasks, return_exceptions=True)
                if client:
                    await client.close()
            await a.sleep(.5)


async def invoke(root, method):
    path = Path((root / "current").read_text())
    if path.parent != root or method not in METHODS:
        raise ValueError("invalid session request")
    client = IPCClient(path, client="org.lispm.session-cli")
    try:
        await client.connect()
        print(json.dumps(await client.call(SERVICE, method, {}, timeout_ms=1800)))
    finally:
        await client.close()


if __name__ == "__main__":
    a.run(invoke(Path(sys.argv[1]).resolve(), sys.argv[2]))
