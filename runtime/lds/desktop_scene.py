# SPDX-License-Identifier: AGPL-3.0-or-later
"""One-shot original Lisp renderer owned by the desktop service host."""
import asyncio as a
import json
import os
from scene import pack

async def install(service, selected=None):
    from launch import application_environment, ROOT, HERE, LDS, stop_child
    env = application_environment(dict(os.environ, LISPM_IV_ROOT=str(ROOT)))
    proc = await a.create_subprocess_exec(env.get("LISPM_EMACS","emacs"),"-Q","--batch",
        "-l",str(HERE/"cold.el"),cwd=ROOT,env=env,stdout=-1)
    try:
        raw,_ = await a.wait_for(proc.communicate(),8)
        if proc.returncode:
            raise RuntimeError("desktop renderer failed")
        scene = json.loads(raw)
        if not scene["icons"]:
            raise RuntimeError("empty desktop")
        keys = {r[0] for r in scene["icons"]}
        await service.control.call(LDS,"scene.install",dict(surface="desktop",blob=pack(scene),
            selected=selected if selected in keys else None))
        await service.checkpoint()
    finally:
        await stop_child(proc)

async def follow_settings(service):
    # Coalesce updates and preserve the last working surface on renderer failure.
    import sys
    from client import IPCError
    dirty = a.Event()
    service.control.on_event("settings.changed", lambda *_: dirty.set())
    await service.control.subscribe("settings.changed")
    while True:
        await dirty.wait()
        await a.sleep(.2)
        dirty.clear()
        try:
            await install(service, service.saved.get("desktop",{}).get("selected"))
        except (a.TimeoutError, OSError, RuntimeError, ValueError, IPCError) as err:
            print("Desktop refresh failed:", err, file=sys.stderr)
