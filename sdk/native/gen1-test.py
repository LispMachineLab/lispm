# SPDX-License-Identifier: AGPL-3.0-or-later
"""Isolated all-app launch and real services smoke test."""
import asyncio, os, sys, tempfile, subprocess
from pathlib import Path
with tempfile.TemporaryDirectory() as tmp:
    os.environ["LISPM_APP_HOME"]=str(Path(tmp)/"home")
    sys.path.insert(0,str(Path(__file__).resolve().parent))
    from host import session, lapp
    from services import IDS
    projects=Path(sys.argv[1]).resolve()
    subprocess.run([str(Path(__file__).with_name("lispm")),"install-essential",str(projects)],check=True)
    async def check(c, owners, tasks):
        for _ in range(200):
            for t in tasks:
                if t.done(): raise RuntimeError("early app exit") from t.exception()
            if all(o.windows and all(w["art"] for w in o.windows.values()) and not o.work for o in owners): break
            await asyncio.sleep(.05)
        else: raise RuntimeError("window startup timeout")
        print("PASS 12 app windows rendered via LDS",flush=True)
        o={k.split(".")[-1]:v for k,v in zip(IDS,owners)}
        from desktop_runtime import DesktopWindows,encode_frame
        import time
        wm=DesktopWindows(c)
        base=await c.handle("size 1 1024 720")
        await wm.refresh()
        assert len(wm.visible)==12,len(wm.visible)
        packet=await wm.compose(base)
        assert len(packet)==2
        print("PASS one desktop packet",len(encode_frame(packet,1)),flush=True)
        serial=0
        async def pointer(op,x,y):
            nonlocal serial
            serial+=1
            assert await wm.route(f"{op} 1 {x} {y} {serial} {time.clock_gettime_ns(time.CLOCK_MONOTONIC)}")
            await wm.refresh()
        r=wm.visible[-1]
        await pointer("down",r["x"]+45,r["y"]+10)
        await pointer("drag",48,40)
        await pointer("up",48,40)
        assert wm.active["x"]==3 and wm.active["y"]==30,wm.active
        await wm.action(wm.active,"min")
        await wm.refresh()
        assert len(wm.shelf)==1
        await wm.compose(base)
        await pointer("down",130,710)
        assert wm.active["id"]==r["id"]
        print("PASS logical drag, minimize, restore, focus",flush=True)
        assert all(owner.menu_label for owner in owners)
        await pointer("double",60,40)
        assert wm.active["shaded"] and wm.active["height"]==r["height"]
        await pointer("double",60,40)
        assert not wm.active["shaded"]
        await pointer("down",170,10)
        assert wm.menu
        await pointer("down",165,48)
        assert wm.active["width"]==1018
        await wm.action(wm.active,"zoom")
        await wm.refresh()
        assert wm.active["width"]==r["width"]
        await c.workspace(2,[1,2])
        await wm.refresh()
        assert not wm.visible
        await c.workspace(1,[1,2])
        await wm.refresh()
        assert len(wm.visible)==12
        print("PASS shade, restore, menu zoom, workspace isolation",flush=True)
        for digit in "123":
            restart=asyncio.create_task(c.resync(restart=True))
            await asyncio.sleep(0)
            o["calculator"].enqueue(f"char 1 {ord(digit)} 0")
            await restart
            for _ in range(100):
                if digit in o["calculator"].windows[1]["art"] and not o["calculator"].busy and o["calculator"].events.empty(): break
                await asyncio.sleep(.02)
            assert all(not task.done() for task in tasks)
            await wm.refresh()
            assert len(wm.visible)==12,len(wm.visible)
        assert "123" in o["calculator"].windows[1]["art"]
        print("PASS twelve surfaces rebound after LDS restart",flush=True)
        import xml.etree.ElementTree as ET
        editor=o["textedit"]
        number=next(iter(editor.windows))
        for height in (560,720,420):
            editor.enqueue(f"size {number} 740 {height}")
            for _ in range(100):
                await asyncio.sleep(.02)
                root=ET.fromstring(editor.windows[number]["art"])
                if int(root.get("height"))==height: break
            assert int(root.get("height"))==height
            paper=max(int(r.get("height")) for r in root if r.get("fill","").lower()=="#ffffff")
            assert paper>=height-180,(height,paper)
            print("PASS TextEdit canvas and paper heights",height,paper,flush=True)
        async def call(app,method,*args):
            result=await o[app].services.invoke(method,list(args))
            print("PASS",app,method,repr(result)[:180],flush=True)
            return result
        assert "Downloads" in o["finder"].windows[1]["art"]
        await call("finder","files.mkdir","Folder")
        base=c.document_root
        (base/"Folder"/"example.txt").write_text("example")
        assert "Folder/" in await call("finder","files.list","")
        assert "Folder/example.txt" in await call("finder","files.search","","example")
        await call("finder","files.copy","Folder/example.txt","copy.txt")
        token=await call("finder","files.trash","copy.txt")
        await call("finder","files.restore",token)
        assert (base/"copy.txt").read_text()=="example"
        for app,method,args in [("finder","files.info",["../outside"]),("calculator","files.list",[""])]:
            try: await call(app,method,*args)
            except (ValueError,PermissionError): print("PASS access denied",app,flush=True)
            else: raise AssertionError("unexpected authorization")
        assert "org.lispm.finder" in await call("applicationmanager","packages.list")
        assert "org.lispm.clock" in await call("taskmanager","tasks.list")
        await call("systeminformation","info.read")
        await call("systemconsole","logs.read")
        await call("controlpanels","settings.save",'{"LISPM_APP_CREDITS":64}')
        assert await call("controlpanels","settings.desktop")=="Iris 1 1 0"
        await call("controlpanels","settings.appearance","Pine","1","0","0")
        assert await call("controlpanels","settings.desktop")=="Pine 1 0 1"
        try: await call("controlpanels","settings.appearance","Slate","0","1","0")
        except ValueError: pass
        else: raise AssertionError("stale settings accepted")
        await call("stickies","data.write","note.txt","hello")
        assert await call("stickies","data.read","note.txt")=="hello"
        assert "LispM" in await call("helpviewer","help.read","0")
        await call("finder","files.edit","copy.txt")
        for _ in range(150):
            if "Home/copy.txt" in editor.services.docs and not editor.work: break
            await asyncio.sleep(.03)
        assert "Home/copy.txt" in editor.services.docs
        assert await call("textedit","documents.save","Home/copy.txt","Edited")=="Edited"
        assert (base/"copy.txt").read_text()=="Edited"
        (base/"copy.txt").write_text("External edit")
        try: await call("textedit","documents.save","Home/copy.txt","Wrong")
        except ValueError: pass
        else: raise AssertionError("external edit lost")
        assert (base/"copy.txt").read_text()=="External edit"
        print("PASS Finder handoff and conflict protection")
        await wm.refresh()
        await pointer("down",324,8)
        assert wm.menu=="windows" and len(wm.choices())==12
        await pointer("key",125,0)
        chosen=wm.choices()[wm.highlight][1]
        await pointer("key",36,0)
        assert wm.active["id"]==chosen["id"]
        await c.launch_essential(-2)
        await wm.refresh()
        assert wm.active["title"]=="Finder"
        await asyncio.sleep(.2)
        assert "Trash" in o["finder"].windows[1]["art"]
        await c.launch_essential(-1)
        await wm.refresh()
        print("PASS Window menu, keyboard activation and Trash")
        await call("textedit","documents.open","test.txt")
        assert await call("textedit","documents.save","test.txt","Actual text")=="Actual text"
        assert (Path(o["textedit"].row["support"])/"test.txt").read_text()=="Actual text"
        await asyncio.sleep(1)
        for t in tasks:
            if t.done(): raise RuntimeError("app exited during smoke") from t.exception()
        print("PASS apps remained active",flush=True)
        await wm.refresh()
        victim=o["calculator"]
        failed=c.running[victim.row["id"]][1]
        victim.child.kill()
        await asyncio.wait_for(asyncio.gather(failed,return_exceptions=True),5)
        assert failed.exception() and victim.row["id"] not in c.running
        tasks.remove(failed)
        await wm.refresh()
        assert len(wm.visible)==11 and c.cl.returncode is None
        await wm.action(wm.active,"close")
        for _ in range(100):
            await asyncio.sleep(.02)
            if len(c.running)==10: break
        assert len(c.running)==10
        await wm.refresh()
        assert len(wm.visible)==10
        print("PASS crash isolation and independent close",flush=True)
    asyncio.run(session(list(IDS),check))
