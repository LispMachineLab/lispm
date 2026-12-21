# SPDX-License-Identifier: AGPL-3.0-or-later
"""Exercise the real NSWindow adapter, with independent Common Lisp owners."""
import asyncio as a,json,sys,os,time,tempfile
from pathlib import Path
sys.path.insert(0,str(Path(__file__).resolve().parent))
from desktop_runtime import Control,LDS,Retained,pack,stop_child,supervise,Profile
from session_usage import sample,survivors

async def check(root,physical):
    c=Control()
    c.desktop=True
    c.svc=Retained(workers=True)
    c.profile=Profile(root)
    c.cl=None
    owners={}
    task=None
    seen={}
    counts={}
    async def call(method,**kw):
        return await c.svc.control.call(LDS,method,dict(display="frames-apps",**kw))
    async def catalog():
        return {r["id"]:r for r in (await call("surface.list"))["surfaces"]}
    async def install(key,owner):
        drawing=await owner.dispatch("size",320,180)
        await c.svc.control.call(LDS,"scene.install",dict(surface=key,blob=pack(drawing)))
    events=a.Queue(maxsize=64)
    def receive(data,row):
        if data.get("display")=="frames-apps" and data["target"] in owners:
            events.put_nowait(data)
    async def consume():
        while True:
            row=await events.get()
            key=row["target"]
            event=row["event"]
            op=event["phase"]
            owner=owners[key]
            if op=="close":
                await call("surface.destroy",surface=key,incarnation=event["incarnation"])
            elif op in ("down","up","cancel","drag"):
                state=await owner.dispatch(op,event["x"],event["y"])
                counts[key]=state["actions"]
                print(key,op,event,state,flush=True)
                if op in ("down","up","cancel"):
                    status=await c.svc.control.call(LDS,"scene.checkpoint",dict(surface=key))
                    await c.svc.control.call(LDS,"scene.input",dict(surface=key,scene=status["scene"],
                        sequence=status["sequence"],action="click" if state["pressed"] else "clear",
                        x=event["x"],y=event["y"]))
    consumer=None
    try:
        await c.svc.start()
        await c.start_owner()
        await c.svc.control.subscribe("lds.input")
        c.svc.control.on_event("lds.input",receive)
        consumer=a.create_task(consume())
        if not physical: os.environ["LDS_TEST"]="windows"
        probe=Path(__file__).resolve().parent/"build/bridge"
        task=a.create_task(supervise(c,True,None if physical else probe))
        for _ in range(100):
            if task.done(): await task
            if getattr(c,"synced_space",None): break
            await a.sleep(.1)
        assert getattr(c,"synced_space",None)
        for i in range(3):
            await a.sleep(.5)
            row=sample(required=[c.cl.pid,c.svc.hub.children["lds"].pid,c.svc.hub.broker.proc.pid])
            assert len(row["processes"])>=5
            seen.update(row["processes"])
            print(json.dumps(dict(phase="idle",physical=physical,**row)),flush=True)
        if row["footprint_bytes"]>=1024**3: raise RuntimeError("idle footprint above target")
        for i,key in enumerate(("alpha","beta")):
            owner=Control()
            await owner.start_owner()
            owners[key]=owner
            await install(key,owner)
            await call("surface.create",id=key,title="LispM • "+key,kind="frame",
                       x=130+350*i,y=350,width=320,height=180,z=i+1)
        await a.sleep(1)
        row=sample(required=[o.cl.pid for o in owners.values()])
        seen.update(row["processes"])
        print(json.dumps(dict(phase="two-windows",physical=physical,**row)),flush=True)
        if physical:
            print("Click both controls, move, resize, minimize, restore, close both windows then shut down from Special.",flush=True)
            await task
            if len(await catalog())!=1: raise RuntimeError("close both windows first")
            if not all(counts.get(k,0)>0 for k in owners): raise RuntimeError("missing real control activations")
        else:
            for _ in range(40):
                if counts==dict(alpha=1,beta=1): break
                if consumer.done(): await consumer
                if task.done(): await task
                await a.sleep(.1)
            assert counts==dict(alpha=1,beta=1),counts
            await call("surface.configure",surface="alpha",x=330,y=240,width=400,height=280)
            await call("surface.configure",surface="beta",visible=False)
            await a.sleep(.8)
            await call("surface.configure",surface="beta",visible=True)
            await a.sleep(.8)
            for key in owners: await call("surface.destroy",surface=key)
            await a.wait_for(task,6)
            assert len(await catalog())==1
        if consumer.done(): await consumer
    finally:
        for t in (consumer,task):
            if t and not t.done():
                t.cancel()
                await a.gather(t,return_exceptions=True)
        for o in owners.values(): await stop_child(o.cl)
        await stop_child(c.cl)
        await c.svc.close()
        c.profile.close()
    await a.sleep(.3)
    assert not survivors(seen)
    print("PASS two AppKit controls, distinct SBCL owners, LDS delivery and sampled child cleanup",flush=True)

with tempfile.TemporaryDirectory() as home:
    a.run(check(Path(home),"--gui" in sys.argv))
