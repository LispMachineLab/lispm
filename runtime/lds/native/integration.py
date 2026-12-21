# SPDX-License-Identifier: AGPL-3.0-or-later
"""Internal client on an inherited broker endpoint. No installed application."""
import asyncio as a
import sys
from pathlib import Path
from types import SimpleNamespace
sys.path.insert(0,str(Path(__file__).resolve().parent))
from desktop_runtime import Control,Retained,LDS,stop_child
from client import IPCClient,IPCError

NAME="org.lispm.fixture"

async def exercise(client):
    async def call(method,**kw):
        return await client.call(LDS,method,dict(display="trial",**kw))
    async def route(kind,**kw):
        return (await call("input.dispatch",event=dict(kind=kind,**kw)))["target"]
    await call("session.attach",width=480,height=300,cell_width=80,cell_height=60)
    await call("surface.create",id="main",width=480,height=300,kind="frame")
    await call("surface.create",id="palette",parent="main",width=100,height=60,z=2,kind="panel")
    await route("focus",surface="main")
    await call("display.workspace",workspace=2)
    assert await route("mouse",x=2,y=2)=="root"
    await call("surface.create",id="second",width=320,height=160,kind="frame")
    await route("focus",surface="second")
    await call("display.workspace",workspace=1)
    assert await route("key")=="main" and await route("mouse",x=2,y=2)=="palette"
    row=next(r for r in (await call("surface.list"))["surfaces"] if r["id"]=="main")
    move=dict(surface="main",action="move",workspace=2,revision=row["revision"],incarnation=row["incarnation"])
    await call("display.workspace",**move)
    assert await route("key")=="root"
    await call("display.workspace",workspace=2)
    assert await route("key")=="second" and await route("mouse",x=2,y=2)=="palette"
    snap=await call("display.snapshot")
    try: await call("display.restore",snapshot=dict(snap,surfaces=snap["surfaces"]+[{}]))
    except IPCError: pass
    else: raise AssertionError("invalid snapshot accepted")
    assert await route("key")=="second"
    await call("display.restore",snapshot=snap)
    try: await call("display.workspace",**move)
    except IPCError as e: assert e.code=="stale"
    else: raise AssertionError("replayed move")
    await call("surface.configure",surface="second",visible=False)
    assert await route("mouse",x=240,y=150)=="main"
    ctl=Control()
    ctl.svc=SimpleNamespace(control=client)
    await ctl.start_owner()
    try:
        frame=await ctl.handle("size 1 480 300")
        assert len(frame[1])>2
        await ctl.handle("down 1 240 150")
        await ctl.handle("up 1 240 150")
        assert ctl.actions==1
    finally: await stop_child(ctl.cl)
    result=await client.call("org.lispm.rmr","wait",dict(value=12))
    assert "elapsed_ms" in result
    for key in ("palette","main","second"):
        await call("surface.destroy",surface=key)
    assert len((await call("surface.list"))["surfaces"])==1
    await call("session.detach")

async def child(fd):
    c=IPCClient("fd:"+fd,client=NAME)
    await c.connect()
    done=a.Event()
    async def action(data,_):
        await c.reply(data["id"],dict(accepted=data["method"]=="menu.inspect"))
        done.set()
    try:
        await exercise(c)
        c.on_event("request",action)
        await c.register(NAME,["menu.inspect"])
        print("ready",flush=True)
        await a.wait_for(done.wait(),5)
        await c.unregister(NAME)
    finally: await c.close()

async def parent():
    svc=Retained(workers=True)
    p=None
    try:
        await svc.start()
        with await svc.hub.endpoint() as sock:
            fd=sock.fileno()
            p=await a.create_subprocess_exec(sys.executable,"-IB",__file__,str(fd),pass_fds=(fd,),stdout=-1)
        assert await a.wait_for(p.stdout.readline(),10)==b"ready\n"
        assert (await svc.control.call(NAME,"menu.inspect",{}))["accepted"]
        assert await a.wait_for(p.wait(),5)==0
        assert NAME not in svc.hub.broker.services
        print("PASS independent IPC process, workspace families, focus, atomic restore, stale move, AppKit action, RMR, menu service and cleanup")
    finally:
        await stop_child(p)
        await svc.close()

a.run(child(sys.argv[1]) if len(sys.argv)>1 else parent())
