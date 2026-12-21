# SPDX-License-Identifier: AGPL-3.0-or-later
"""Run from arm64 with python3 -IB sdk/native/mixed.py Essential 15m."""
import asyncio as a, json, os, shutil, subprocess, sys, tempfile, time
from pathlib import Path
here=Path(__file__).resolve().parent
sys.path.insert(0,str(here))
duration={"smoke":4,"15m":900,"1h":3600,"6h":21600,"24h":86400}[sys.argv[2]]
projects=Path(sys.argv[1]).absolute()
records={}
def report(**kw): print(json.dumps(kw),flush=True)
async def check(c,owners,tasks):
    for _ in range(300):
        if all(o.windows and o.windows[1]["art"] for o in owners): break
        await a.sleep(.02)
    assert len(c.running)==12 and all(o.windows for o in owners)
    apps={o.row["name"]:o for o in owners}
    report(owners={str(o.child.pid):name for name,o in apps.items()})
    async def call(name,method,*args):
        return await apps[name].services.invoke(method,list(args))
    base=await c.handle("size 1 1200 800")
    wm=DesktopWindows(c)
    await wm.refresh()
    workload=await c.svc.hub.application("org.example.soak",["task.submit","task.status"])
    epoch=(await workload.call(R,"task.discover"))["epoch"]
    root=c.document_root
    root.mkdir(exist_ok=True)
    (root/"source.txt").write_text("Mixed workload")
    incoming=lapp.ROOT/"Incoming"
    incoming.mkdir()
    shutil.copytree(projects.parent/"Examples/Counter/build/Counter.lapp",incoming/"Counter.lapp")
    await call("ApplicationManager","packages.install","Counter.lapp")
    assert "org.example.counter" in await call("ApplicationManager","packages.list")
    for name in ("One.txt","Two.txt"): await call("TextEdit","documents.open",name)
    for char in "6*7": apps["Calculator"].enqueue(f"char 1 {ord(char)} 0")
    apps["Calculator"].enqueue("menu 1 0 0")
    apps["Clock"].enqueue("down 1 278 176")
    apps["Clock"].enqueue("up 1 278 176")
    try:
        # Read through the service without recording or replacing personal clipboard data.
        await call("CharacterMap","clipboard.paste")
        report(clipboard="read only")
    except (OSError,ValueError,a.TimeoutError):
        report(clipboard="ENVIRONMENT-BLOCKED")
    previous=None
    alarm=False
    start=time.monotonic()
    seq=0
    while time.monotonic()-start<duration:
        seq+=1
        t=time.monotonic()
        task=await workload.call(R,"task.submit",dict(job="wait",value=450,epoch=epoch,sequence=seq,chunks=3,ttl=3000))
        assert "org.lispm.clock" in await call("TaskManager","tasks.list")
        assert "source.txt" in await call("Finder","files.search","","source")
        await call("Finder","files.copy","source.txt","copy.txt")
        assert (root/"copy.txt").read_text()=="Mixed workload"
        (root/"copy.txt").unlink()
        msg=f"step {seq}"
        assert await call("TextEdit","documents.save",("One.txt","Two.txt")[seq%2],msg)==msg
        await call("Stickies","data.write","note.txt",msg)
        assert await call("Stickies","data.read","note.txt")==msg
        await call("ControlPanels","settings.save",'{"LISPM_APP_CREDITS":64}')
        assert "launch" in await call("SystemConsole","logs.read")
        assert await call("HelpViewer","help.read","0")
        await call("SystemInformation","data.write","Report.txt",await call("SystemInformation","info.read"))
        await wm.refresh()
        assert len(wm.visible)>=12 and all(not t.done() for t in tasks)
        focus=time.monotonic()
        await wm.activate(wm.listed[seq%12])
        await wm.refresh()
        packet=encode_frame(await wm.compose(base),seq)
        latency=(time.monotonic()-focus)*1000
        while not task["terminal"]:
            assert time.monotonic()-t<6
            await a.sleep(.05)
            task=await workload.call(R,"task.status",dict(task=task["task"]))
        assert task["state"]=="success",task
        assert "42" in apps["Calculator"].windows[1]["art"].split("6*7")[-1] or ">42" in apps["Calculator"].windows[1]["art"]
        if len(apps["Clock"].windows)>1:
            alarm=True
            apps["Clock"].enqueue("close 2 0 0")
        data=sample(required=[o.child.pid for o in owners])
        records.update(data["processes"])
        report(elapsed=time.monotonic()-start,iteration=seq,bytes=len(packet),focus_to_encode_ms=latency,
               footprints={str(pid):[row["name"],row["footprint"]] for pid,row in data["processes"].items()},
               cpu=cpu_percent(previous,data),memory=data["footprint_bytes"],fds=data["fd_count"],
               processes=data["process_count"],queue=sum(o.events.qsize() for o in owners))
        previous=data
        await a.sleep(max(0,min(5-(time.monotonic()-t),duration-(time.monotonic()-start))))
    await workload.close()
    await call("ApplicationManager","packages.uninstall","org.example.counter")
    report(duration=time.monotonic()-start,iterations=seq,timer_alert=alarm)
with tempfile.TemporaryDirectory() as tmp:
    os.environ["LISPM_APP_HOME"]=tmp
    from host import session,lapp,R
    from services import IDS
    from desktop_runtime import DesktopWindows,encode_frame
    from session_usage import sample,cpu_percent,survivors
    report(revision=(projects.parent/"REVISION").read_text().strip(),requested=duration)
    subprocess.run([here/"lispm","install-essential",projects],check=True)
    a.run(a.wait_for(session(list(IDS),check),duration+90))
    time.sleep(.5)
    left=survivors(records)
    report(survivors=left)
    assert not left
