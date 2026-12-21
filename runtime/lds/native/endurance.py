# SPDX-License-Identifier: AGPL-3.0-or-later
import asyncio as a
import resource
import json, sys, time, tempfile, os
from pathlib import Path
sys.path.insert(0,str(Path(__file__).resolve().parent))
from desktop_runtime import Control, Retained, Profile, stop_child

HERE=Path(__file__).resolve().parent
sys.path.insert(0,str(HERE.parent/"esl"))
from backend import Backend
from lsi import edit

async def compile_control(root):
    proc=await a.create_subprocess_exec("sbcl","--no-userinit","--no-sysinit","--non-interactive",
        "--eval",'(multiple-value-bind (file warnings failure) (compile-file "appkit.lisp" :output-file (sb-ext:posix-getenv "LISPM_TRIAL_FASL")) (declare (ignore warnings)) (assert (and file (not failure))))',
        cwd=HERE,env=dict(os.environ,LISPM_TRIAL_FASL=str(root/"control.fasl")),stdout=-3)
    try:
        assert await a.wait_for(proc.wait(),10)==0
    finally: await stop_child(proc)

async def document(svc,root):
    if not Backend.capabilities()["available"]: return 0
    backend=Backend(svc.hub)
    try:
        token=await backend.start(root)
        async def op(rev,name,*args):
            return await edit(svc.control,token["application"],token["runtime"],
                              token["capability"],token["document"],rev,name,*args)
        rev=(await op(None,"info"))["state"]["revision"]
        rev=(await op(rev,"insert",0,"ไทย"))["state"]["revision"]
        assert (await op(rev,"read",0,3))["value"]=="ไทย"
        return 1
    finally: await backend.close()

def now():
    return time.clock_gettime_ns(time.CLOCK_MONOTONIC)

from session_usage import sample,survivors,cpu_percent

async def test(root,seconds):
    c=Control()
    c.desktop=True
    c.svc=Retained(workers=True)
    c.profile=Profile(root)
    c.cl=None
    tracked={}
    try:
        await c.svc.start()
        await c.start_owner()
        await c.native(f"size 1 480 300 1 {now()}")
        assert await c.native(f"down 1 90 10 1 {now()}") is None
        await c.native(f"down 1 90 10 2 {now()}")
        await c.native(f"up 1 90 25 3 {now()-1000000000}")
        assert not c.quit
        for line in ["down 1 428 40","up 1 200 110","down 1 90 10"]:
            await c.handle(line)
        await c.native(f"origin 1 -810 280 4 {now()}")
        await c.native(f"origin 2 0 0 5 {now()}")
        assert c.profile.value["origin"]==[-810,280]
        before=c.profile.value
        assert len(before["places"])==4
        c.profile.close()
        c.profile=Profile(root)
        assert before==c.profile.value
        t=now()
        c.cl.kill()
        await c.cl.wait()
        packet=await c.handle("up 1 90 25")
        assert not c.quit
        labels={r[5]:r for r in packet[1] if len(r)==7}
        assert labels["Home"][0]==212 and "Shut Down" not in labels
        print(json.dumps(dict(owner_ms=(now()-t)/1e6)),flush=True)
        async def choose(y):
            await c.handle("down 1 450 10")
            return await c.handle(f"up 1 370 {y}")
        await choose(47)
        assert c.profile.value["spaces"]==[[1,before["places"]],[2,[]]]
        c.cl.kill()
        await c.cl.wait()
        await c.recover_owner()
        await choose(25)
        assert c.profile.value["places"]==before["places"]
        await choose(85)
        assert c.profile.value["spaces"]==[[2,[]]],c.profile.value
        await choose(47)
        assert c.profile.value["spaces"]==[[2,[]],[3,[]]]
        print("PASS independent icon layouts, restore, close and stable workspace identity")
        for x in (10,8):
            await c.handle(f"down 1 {x} 290")
            await c.handle(f"up 1 {x} 290")
            assert c.profile.value["collapsed"]==int(x==10)
        await c.handle("down 1 12 10")
        await c.handle("drag 1 90 10")
        assert any(r[5]=="Shut Down" for r in (await c.handle("up 1 90 10"))[1] if len(r)==7)
        await c.handle("key 1 53 0")
        print("PASS strip collapse, restore and title tracking")
        await a.sleep(.25)
        start=time.monotonic()
        next_mix=next_fault=0
        jobs=compiles=documents=dialogs=0
        latencies=[]
        baseline=None
        async def job(delay):
            t=now()
            result=await c.svc.control.call("org.lispm.rmr","wait",{"value":delay})
            latencies.append((now()-t)/1e6)
            assert "elapsed_ms" in result
        async def interact():
            await c.handle("down 1 15 10")
            assert len(await c.handle("up 1 20 24"))==3
            await c.handle("key 1 36 0")
            await choose(25 if c.profile.value["workspace"][0]==2 else 41)
            assert len(c.drawings)<=3

        count=0
        next_sample=0
        metrics=True
        previous=None
        while time.monotonic()-start<seconds:
            if time.monotonic()-start>=next_sample:
                row=dict(seconds=time.monotonic()-start,events=count)
                if metrics:
                    try:
                        required=[c.cl.pid,c.svc.hub.children["lds"].pid,c.svc.hub.broker.proc.pid]
                        row.update(await a.to_thread(sample,None,required))
                        row["stable_cpu_percent"]=cpu_percent(previous,row)
                        previous=row
                        tracked=row["processes"]
                        if len(tracked)<4: raise RuntimeError("incomplete process accounting")
                        if baseline is None: baseline=row["rss_kib"]
                        row["rss_delta_kib"]=row["rss_kib"]-baseline
                    except OSError as exc:
                        row.update(metrics="ENVIRONMENT-BLOCKED",reason=str(exc))
                row.update(jobs=jobs,compiles=compiles,dialogs=dialogs,documents=documents,
                           pending=len(c.svc.control._pending),cache=len(c.drawings),
                           wait_job_max_ms=max(latencies,default=None),supervisor_peak_bytes=resource.getrusage(resource.RUSAGE_SELF).ru_maxrss)
                latencies.clear()
                print(json.dumps(row),flush=True)
                next_sample+=10
            elapsed=time.monotonic()-start
            if elapsed>=next_mix:
                with tempfile.TemporaryDirectory(dir=root) as work:
                    results=await a.gather(interact(),job(10),job(20),compile_control(root),document(c.svc,Path(work)))
                    documents+=results[-1]
                dialogs+=1
                jobs+=2
                compiles+=1
                next_mix=elapsed+10
            if elapsed>=next_fault:
                t=now()
                child=c.svc.hub.children["lds"]
                if child.returncode is not None: raise RuntimeError("unexpected LDS exit")
                child.kill()
                await child.wait()
                await c.resync(restart=True)
                assert await c.frame(c.generation)
                print(json.dumps(dict(lds_recovery_ms=(now()-t)/1e6)),flush=True)
                next_fault=elapsed+300
            t=now()
            packet,result=await a.gather(c.handle("key 1 125 0"),
                c.svc.control.call("org.lispm.rmr","echo",{"value":count%30001}))
            assert packet and "elapsed_ms" in result
            if count%100==0:
                print(json.dumps(dict(cycle_ms=(now()-t)/1e6)),flush=True)
            count+=1
            await a.sleep(.015)
        print(json.dumps(dict(seconds=time.monotonic()-start,events=count,jobs=jobs,compiles=compiles,dialogs=dialogs,documents=documents)),flush=True)
    finally:
        await stop_child(c.cl)
        await c.svc.close()
        c.profile.close()
    if tracked:
        await a.sleep(.25)
        remaining=survivors(tracked)
        print(json.dumps(dict(survivors=remaining)),flush=True)
        assert not remaining
    (root/"desktop.json").write_text("{")
    p=Profile(root)
    assert not p.value and list(root.glob("previous-*.json"))
    p.close()
    print("PASS owner recovery, invalid state, delayed and duplicate input, mixed service workload")

seconds=int(sys.argv[1])
if seconds not in (0,90,3600,21600,86400): raise SystemExit("use 0, 90, 3600, 21600 or 86400")
with tempfile.TemporaryDirectory() as d:
    a.run(test(Path(d),seconds))
