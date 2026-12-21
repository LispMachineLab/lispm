# SPDX-License-Identifier: AGPL-3.0-or-later
"""Exercise actual graphical viewer and application host without an editor."""
import asyncio as a
import json
import os
import sys
import tempfile
from pathlib import Path
sys.path.insert(0,str(Path(__file__).resolve().parent))
from launch import ROOT,HERE,Retained,create_pool,stop_child,application_environment
from desktop_scene import install
from test_retained import fixture_env
from app_link import SERVICE
from client import IPCError

async def exercise(root):
    service=Retained(workers=True)
    endpoint=root/"probe.sock"
    pool=service.hub.broker.pool=create_pool(root)
    env=dict(fixture_env(str(root)),LISPM_LDS_TEST=str(root),LISPM_IV_ROOT=str(ROOT),
             LISPM_SHARED_APPS="1",LISPM_LDS_ENDPOINT=str(endpoint),LISPM_IV_POOL=pool)
    os.environ.update(env)
    gui=env["LISPM_EMACS"]
    peers=[]
    async def wait(predicate):
        for _ in range(250):
            if any(p.returncode is not None for p in peers):
                raise RuntimeError("GUI peer exited")
            try:
                if await predicate():
                    return
            except IPCError:
                pass
            await a.sleep(.1)
        raise TimeoutError("cold GUI milestone")
    try:
        await service.start(endpoint)
        await service.start_desktop(root/"desktop.json")
        await install(service)
        for args,child_env in [(["-l",str(HERE/"viewer.el"),"-l",str(HERE/"fixture.el")],env),
                               (["-l",str(HERE/"app-host.el")],application_environment(env))]:
            peers.append(await a.create_subprocess_exec(gui,"-Q","--no-splash",*args,cwd=ROOT,env=child_env))
        async def drawn():
            if not (root/"viewer").exists():
                return False
            row=json.loads((root/"viewer").read_text())
            return row["visible"] and row["hash"] and row["draws"]>0
        await wait(drawn)
        async def ready():
            return "running" in await service.control.call(SERVICE,"list",{})
        await wait(ready)
        for key in ("org.lispm.stickies","org.lispm.settings-apps"):
            result=await service.control.call(SERVICE,"open",{"id":key})
            assert result["accepted"]
            async def opened():
                return key in (await service.control.call(SERVICE,"list",{}))["running"]
            await wait(opened)
        print("PASS graphical cold viewer draw, Stickies and Apps registration without editor")
    finally:
        for p in peers:
            await stop_child(p)
        await service.close()
if __name__=="__main__":
    with tempfile.TemporaryDirectory(dir="/tmp") as tmp:
        a.run(exercise(Path(tmp)))
