# SPDX-License-Identifier: AGPL-3.0-or-later
"""Sequential, bounded stdio adapter between an Emacs process and Unified IPC."""
import asyncio as a
import json
import sys
import os
import time
from pathlib import Path

HERE = Path(__file__).resolve().parent
sys.path[:0] = [str(HERE), str(HERE.parent / "ipc")]
from app_link import SERVICE, application_service
from scene import pack, unpack, MAX_BYTES
from client import IPCClient, IPCError
from frames import sync_frames


async def serve(role, endpoint):
    reader = a.StreamReader(limit=MAX_BYTES + 4096)
    transport, _ = await a.get_running_loop().connect_read_pipe(
        lambda: a.StreamReaderProtocol(reader), sys.stdin.buffer)
    if Path(endpoint).name == "current":
        pointer = Path(endpoint)
        endpoint = pointer.read_text()
        if Path(endpoint).parent != pointer.parent or not endpoint.endswith(".sock"):
            raise ValueError("invalid host endpoint")
    client = IPCClient(endpoint, client="org.lispm." + role,
                       role="service" if role == "apps" else "client")
    allowed = {"apps": (), "invoke": (), "desktop": ("native.sync",), "textedit": ("native.sync",), "primary": ("native.sync",), "editor": ("install", "pulse", "sync"), "viewer": ("poll", "input", "app.launch", "app.close", "status")}[role]
    frame_task = None
    snapshot = None
    next_poll = 0
    try:
        await client.connect()
        if role == "desktop":
            def invalidate(*_):
                nonlocal next_poll
                next_poll = 0
            client.on_event("settings.changed", invalidate)
            await client.subscribe("settings.changed")
        if role == "invoke":
            msg = json.loads(await reader.readline())
            result = await client.call(SERVICE, msg.pop("op"), msg, timeout_ms=1800)
            print(json.dumps(result), flush=True)
            return
        if role == "apps":
            handler = a.create_task(application_service(client, reader,
                lambda obj: print(json.dumps(obj), flush=True)))
            try:
                await a.wait([handler, client.reader_task], return_when=a.FIRST_COMPLETED)
            finally:
                handler.cancel()
                await a.gather(handler, return_exceptions=True)
            return
        while True:
            line = await reader.readline()
            if not line:
                break
            msg = json.loads(line)
            commands = []
            frames = msg.pop("frames", None)
            if role == "viewer" and frames is not None and (not frame_task or frame_task.done()):
                if frame_task:
                    if not frame_task.exception():
                        commands = frame_task.result()
                frame_task = a.create_task(sync_frames(client, role, frames))
            method = msg.pop("method")
            if method not in allowed:
                raise ValueError("wrong role")
            try:
                if method == "native.sync":
                    # Native state is provided by the owning Emacs frame, never
                    # reconstructed as an SVG or replayed after a disconnect.
                    display_role = "viewer" if role == "desktop" else role
                    commands = await sync_frames(client, display_role, frames)
                    row = {"online": True, "windows": commands}
                    if role == "desktop" and ("write" in msg or time.monotonic() >= next_poll):
                        op = "settings.write" if "write" in msg else "settings.read"
                        try:
                            row["preferences"] = await client.call("org.lispm.settings", op,
                                msg.get("write", {}), timeout_ms=1800)
                        except (IPCError, a.TimeoutError):
                            if "write" in msg:
                                row["preferences"] = {"error":"unknown"}
                        next_poll = time.monotonic()+2
                    print(json.dumps(row), flush=True)
                    continue
                if method == "status":
                    stats = await client.stats()
                    apps = await client.call("org.lispm.desktop", "app.list", {}, timeout_ms=1200)
                    print(json.dumps({"appEvent": "status", "slots": stats.get("admission", {}),
                                      "pending": stats["pending"], "rmr": stats["rmr"],
                                      "apps": [row["id"] for row in apps["apps"]]}), flush=True)
                    continue
                if method.startswith("app."):
                    await client.call("org.lispm.desktop", method,
                                      {"id": "org.lispm.finder", "name": "Finder",
                                       "single_instance": True}, timeout_ms=1200)
                    print(json.dumps({"appEvent": method}), flush=True)
                    continue
                if method == "install":
                    msg["blob"] = pack(msg.pop("drawing"))
                row = await client.call("org.lispm.lds", "scene." + method, msg, timeout_ms=1500)
                if os.getenv("LISPM_SHARED_APPS"):
                    if snapshot and snapshot.done():
                        try:
                            row["hostApps"] = snapshot.result()
                        except (IPCError, a.TimeoutError):
                            row["hostApps"] = {}
                        snapshot = None
                    if snapshot is None and time.monotonic() >= next_poll:
                        next_poll = time.monotonic() + 2
                        snapshot = a.create_task(client.call(SERVICE, "list", {}, timeout_ms=750))
                if "svg" in row:
                    row["svg"] = unpack(row["svg"])
            except IPCError as error:
                if error.code == "disconnected":
                    print(json.dumps({"error": "lost"}), flush=True)
                    break
                row = {"error": error.code}
            if commands:
                row["windows"] = commands
            print(json.dumps(row, ensure_ascii=False, separators=(",", ":")), flush=True)
    finally:
        if frame_task:
            frame_task.cancel()
            await a.gather(frame_task, return_exceptions=True)
        if snapshot:
            snapshot.cancel()
            await a.gather(snapshot, return_exceptions=True)
        transport.close()
        await client.close()


if __name__ == "__main__":
    a.run(serve(*sys.argv[1:]))
