# SPDX-License-Identifier: AGPL-3.0-or-later
"""Converge live frame snapshots into the existing LDS surface registry."""
from client import IPCError

async def sync_frames(client, role, frames):
    display = "frames-" + role
    async def call(method, **params):
        return await client.call("org.lispm.lds", method, dict(display=display, **params), timeout_ms=750)
    try:
        catalog = await call("surface.list")
    except IPCError as exc:
        if exc.code != "unknown-service":
            raise
        await call("session.attach", width=8192, height=8192, cell_width=128, cell_height=128)
        catalog = await call("surface.list")
    old = {r["id"]:r for r in catalog["surfaces"] if r["id"] != "root"}
    live = {r["id"]:r for r in frames}
    if len(live) != len(frames) or len(live)>48 or "root" in live:
        raise ValueError("bad frame snapshot")
    for key in old.keys()-live.keys():
        await call("surface.destroy", surface=key)
    for key, row in live.items():
        attrs = {k:row[k] for k in ("x","y","width","height","visible","title","z")}
        if key not in old:
            await call("surface.create", id=key, kind="frame", **attrs)
        elif any(old[key][k]!=v for k,v in attrs.items()):
            await call("surface.configure", surface=key, **attrs)
    focus = next((k for k,r in live.items() if r["visible"] and r["focused"]),None)
    if focus != catalog.get("focused"):
        await call("input.dispatch", event={"kind":"focus","surface":focus})
    import time
    start = time.time()
    pending = await call("surface.take")
    return [dict(row, until=start+row["ttl"]) for row in pending["commands"]]
