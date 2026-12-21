# SPDX-License-Identifier: AGPL-3.0-or-later
"""One outstanding handoff to the host. Never retry a launch on disconnect."""
import asyncio as a
import json
import re
import time
import uuid
from client import IPCError
from frames import sync_frames

SERVICE = "org.lispm.applications"
DESKTOP = "org.lispm.desktop"
KEY = re.compile(r"[a-z][a-z0-9-]*(?:\.[a-z][a-z0-9-]*){1,7}")


def valid(key):
    return isinstance(key, str) and len(key) <= 100 and KEY.fullmatch(key)


async def reconcile(client, running):
    # Restore the desktop's window model, never execute a bundle from a snapshot.
    data = await client.call(DESKTOP, "app.list", {}, timeout_ms=1000)
    owned = {r["id"] for r in data["apps"] if r["kind"] == "iv-host" and r["running"]}
    for key in sorted(owned ^ running)[:8]:
        op = "app.launch" if key in running else "app.close"
        await client.call(DESKTOP, op, dict(id=key, name=key, kind="iv-host",
                                           single_instance=True), timeout_ms=1000)


async def application_service(client, reader, emit):
    pending = None
    running = set()
    installed = []
    frames = None
    tasks = set()
    settings = {}

    def reply(fid, result):
        if len(tasks) >= 32:
            return  # Broker enforces the caller deadline.
        task = a.create_task(a.wait_for(client.reply(fid, result), 1))
        tasks.add(task)
        def done(future):
            tasks.discard(future)
            if not future.cancelled():
                future.exception()
        task.add_done_callback(done)

    def request(data, _):
        nonlocal pending
        fid, op, body = data["id"], data["method"], data.get("params") or {}
        if op in ("settings.read", "settings.write", "document.edit"):
            if len(settings) >= 8 or not isinstance(body, dict) or len(json.dumps(body)) > 1024:
                reply(fid, {"error":"busy-or-invalid"})
                return
            token = uuid.uuid4().hex
            def expire():
                if settings.pop(token, None):
                    reply(fid, {"error":"unknown"})
            settings[token] = (fid, a.get_running_loop().call_later(1.6, expire))
            emit(dict(op=op, body=body, token=token, sent=time.time()))
            return
        if op == "list":
            reply(fid, {"running": sorted(running), "installed": installed})
            return
        args = body.get("args", [])
        if pending is not None and time.monotonic() >= pending[2]:
            reply(pending[0], {"accepted": False, "unknown": True})
            pending = None
        if (pending is not None or op not in ("open", "close") or
                not valid(body.get("id")) or not isinstance(args, list) or
                len(args) > 32 or not all(isinstance(s, str) for s in args) or
                len(json.dumps(args)) > 8192):
            reply(fid, {"accepted": False})
            return
        token = uuid.uuid4().hex
        pending = (fid, token, time.monotonic()+1.5)
        emit(dict(id=body["id"], op=op, args=args, sent=time.time(), token=token))

    async def sync_native():
        while True:
            if frames is not None:
                try:
                    commands = await a.wait_for(sync_frames(client, "apps", frames), 3)
                    if commands:
                        emit({"windows": commands})
                except (OSError, a.TimeoutError, IPCError, ValueError):
                    pass
            await a.sleep(.5)

    async def sync():
        # Model reconciliation is independent of the request/ack reader.
        # Do not serialize a long model resync ahead of an acknowledgement.
        while True:
            try:
                await a.wait_for(reconcile(client, set(running)), 3)
            except (OSError, a.TimeoutError, IPCError):
                pass
            await a.sleep(.5)

    client.on_event("request", request)
    await client.register(SERVICE, ["open", "close", "list"])
    await client.register("org.lispm.settings", ["settings.read", "settings.write"])
    await client.register("org.lispm.esl", ["document.edit"])
    sync_task = a.create_task(sync())
    native_task = a.create_task(sync_native())
    try:
        while True:
            try:
                line = await a.wait_for(reader.readline(), 1)
            except a.TimeoutError:
                # A vanished or suspended owner must not wedge admission.
                if pending is not None and time.monotonic() >= pending[2]:
                    reply(pending[0], {"accepted": False, "unknown": True})
                    pending = None
                continue
            if not line or len(line) > 65536:
                return
            row = json.loads(line)
            if "changed" in row:
                await a.wait_for(client.publish("settings.changed", {"version":row["changed"]}), 1)
            elif "settings" in row:
                entry = settings.pop(row.get("token"), None)
                if entry:
                    entry[1].cancel()
                    reply(entry[0],row["settings"])
            elif "running" in row:
                if len(row["running"]) > 256 or not all(map(valid, row["running"])):
                    raise ValueError("bad application snapshot")
                installed = row.get("installed", [])
                if len(installed) > 256 or not all(map(valid, installed)):
                    raise ValueError("bad installed IDs")
                running = set(row["running"])
                frames = row.get("frames")
            elif pending is not None and row.get("token") == pending[1]:
                reply(pending[0], {"accepted": row.get("accepted") is True})
                pending = None
    finally:
        for _, timer in settings.values():
            timer.cancel()
        sync_task.cancel()
        native_task.cancel()
        await a.gather(sync_task, native_task, return_exceptions=True)
        if tasks:
            await a.gather(*tasks, return_exceptions=True)
