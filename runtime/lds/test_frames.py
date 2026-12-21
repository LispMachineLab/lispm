# SPDX-License-Identifier: AGPL-3.0-or-later
import asyncio as a
import sys
from pathlib import Path
sys.path.insert(0,str(Path(__file__).resolve().parent))
from launch import Retained, LDS
from frames import sync_frames
from client import IPCError

async def test():
    s=Retained()
    try:
        await s.start()
        c=s.control
        async def route(kind, **kw):
            return (await c.call(LDS,"input.dispatch",dict(display="frames-apps",event=dict(kind=kind,**kw))))["target"]
        one=dict(id="f1",title="finder",x=5,y=5,width=600,height=400,visible=True,z=1,focused=True)
        two=dict(one,id="f2",title="notes",z=2,focused=False)
        await sync_frames(c,"apps",[one,two])
        catalog=await c.call(LDS,"surface.list",dict(display="frames-apps"))
        row=next(r for r in catalog["surfaces"] if r["id"]=="f1")
        request=dict(display="frames-apps",surface="f1",revision=row["revision"],
                     incarnation=row["incarnation"],action="move",x=30,y=50)
        await c.call(LDS,"surface.request",request)
        actions=await sync_frames(c,"apps",[one,two])
        assert len(actions)==1 and actions[0]["x"]==30
        assert not await sync_frames(c,"apps",[one,two])
        assert await route("key")=="f1"
        assert await route("mouse",x=20,y=20)=="f2"
        one.update(visible=False,focused=False)
        two.update(x=500,width=800)
        await sync_frames(c,"apps",[one,two])
        assert await route("key")=="root" and await route("mouse",x=20,y=20)=="root"
        try:
            await route("focus",surface="f1")
        except IPCError:
            pass
        else:
            raise AssertionError("hidden focus")
        one.update(visible=True,focused=True)
        await sync_frames(c,"apps",[one])
        assert await route("text")=="f1"
        await sync_frames(c,"viewer",[dict(one,id="fv")])
        assert await route("key")=="root"
        await sync_frames(c,"apps",[one])
        other=await c.call(LDS,"surface.list",dict(display="frames-viewer"))
        assert not other["focused"] and await route("key")=="f1"
        await sync_frames(c,"primary",[dict(one,id="fp")])
        assert await route("key")=="root"
        primary=await c.call(LDS,"surface.list",dict(display="frames-primary"))
        assert primary["focused"]=="fp"
        frame=next(r for r in primary["surfaces"] if r["id"]=="fp")
        await c.call(LDS,"surface.request",dict(display="frames-primary",surface="fp",
            revision=frame["revision"],incarnation=frame["incarnation"],action="resize",width=700,height=500))
        commands=await sync_frames(c,"primary",[dict(one,id="fp")])
        assert len(commands)==1 and commands[0]["width"]==700
        assert not await sync_frames(c,"primary",[dict(one,id="fp")])
        await sync_frames(c,"apps",[one])
        assert await route("key")=="f1"
        print("PASS three-runtime logical focus transfer and single-delivery native resize")
        await s.recover()
        await sync_frames(c,"apps",[one])
        assert await route("key")=="f1"
        try:
            await c.call(LDS,"surface.request",request)
        except IPCError as err:
            assert err.code=="stale",err
        else:
            raise AssertionError("old incarnation accepted")
        await sync_frames(c,"apps",[])
        assert await route("key")=="root"
        print("PASS private LDS frame model, focus, hit testing, resize, hide, restore, restart, destroy")
    finally:
        await s.close()
a.run(test())
