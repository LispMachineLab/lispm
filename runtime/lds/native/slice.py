# SPDX-License-Identifier: AGPL-3.0-or-later
"""Source-only AppKit fixtures and regression assertions."""
from pathlib import Path
import sys
import asyncio as a
sys.path.insert(0,str(Path(__file__).resolve().parent))
from desktop_runtime import pack, run, LDS, Control, Retained, stop_child, HERE

async def check(c,desktop):
    if desktop:
        def labels(packet):
            return {r[5]:r for group in packet[1:] for r in group if len(r)==7}
        initial=await c.handle("size 1 480 300")
        assert set(labels(initial))>={"Home","Trash","View","Special","λ","Workspace 1"}
        await c.handle("down 1 15 10")
        dialog=await c.handle("up 1 20 24")
        assert len(dialog)==3 and "About LispM" in labels(dialog)
        catalog=await c.svc.control.call(LDS,"surface.list",dict(display="frames-viewer"))
        assert catalog["focused"]=="dialog"
        assert {row["id"] for row in catalog["surfaces"]}=={"root","desktop","dialog"}
        await c.handle("key 1 36 0")
        await c.handle("down 1 450 10")
        assert "Workspace 2" in labels(await c.handle("up 1 370 47"))
        assert labels(initial)["Home"][:2]==[428,80]
        assert labels(await c.handle("key 1 125 0"))["Home"][4]==0xffffff
        assert labels(await c.handle("key 1 126 0"))["Trash"][4]==0xffffff
        await c.handle("down 1 428 40")
        await c.handle("drag 1 200 110")
        assert labels(await c.handle("up 1 200 110"))["Home"][0]==212
        old_lds=c.svc.hub.children["lds"]
        old_lds.kill()
        await old_lds.wait()
        restored=await c.handle("down 1 90 10")
        assert labels(restored)["Home"][0]==212 and "Shut Down" not in labels(restored)
        assert c.svc.hub.children["lds"].pid!=old_lds.pid
        assert "Arrange Icons" in labels(await c.handle("context 1 25 30"))
        await c.handle("key 1 125 0")
        assert labels(await c.handle("key 1 36 0"))["Home"][0]==428
        assert labels(await c.handle("key 1 11 6"))["Home"][0]==348
        await c.handle("down 1 88 10")
        await c.handle("up 1 88 10")
        await c.handle("up 1 90 25")
        assert not c.quit
        await c.handle("down 1 90 25")
        await c.call("input",scene=c.state["scene"],sequence=c.state["sequence"],action="clear")
        assert "Shut Down" not in labels(await c.handle("up 1 90 25")) and not c.quit
        await c.handle("size 2 500 300")
        await c.handle("down 2 90 10")
        await c.svc.control.call(LDS,"scene.install",dict(surface="other",blob=pack(c.last_drawing)))
        await c.svc.control.call(LDS,"scene.sync",dict(keys=["desktop","other"],visible=["desktop","other"],focus="other"))
        assert await c.handle("up 2 90 25") is None and not c.quit
        assert (await c.call("poll"))["focus"]=="other"
        await c.handle("down 2 90 10")
        await c.handle("drag 2 90 25")
        await c.handle("up 2 90 25")
        assert c.quit
        print("PASS LDS crash recovery without replay, desktop artwork, selection, drag, menu, arrange, stale shutdown rejected, shutdown")
        return
    else:
        normal=await c.handle("size 1 320 180")
        assert len(normal[1])==14 and normal[1][1]==[112,75,96,30,0xcccccc]
        old=c.state.copy()
        pressed=await c.handle("down 1 150 80")
        assert pressed[1][1][-1]==0x888888
        assert await c.handle("drag 1 0 0")==normal
        assert await c.handle("drag 1 140 85")==pressed
        assert await c.handle("up 1 140 85")==normal
        assert c.actions==1
        for op in ("up 1 140 85","down 1 0 0","drag 1 140 85","up 1 140 85"):
            assert await c.handle(op)==normal and c.actions==1
        await c.handle("down 1 140 85")
        assert await c.handle("up 1 0 0")==normal and c.actions==1
        await c.handle("down 1 140 85")
        assert (await c.handle("size 2 640 360"))[1][1][:2]==[272,165]
        await c.handle("up 2 300 180")
        assert c.actions==1
        assert await c.handle("down 1 300 180") is None
        assert not (await c.call("input",action="clear",scene=old["scene"],sequence=0))["accepted"]
        await c.handle("down 2 300 180")
        await c.call("input",scene=c.state["scene"],sequence=c.state["sequence"],action="clear")
        assert await c.handle("up 2 300 180") is None
        assert (await c.dispatch("cancel",0,0))["actions"]==1
        assert await c.handle("up 2 300 180") is None
        await c.handle("size 3 320 180")
        assert "elapsed_ms" in await c.svc.control.call("org.lispm.rmr","echo",{"value":42})
        print("PASS SBCL bevel, LDS press/drag/release/resize/stale rejection, RMR echo. Private sockets only.")
        return

if __name__=="__main__":
    a.run(run("--desktop" in sys.argv,check if "--test" in sys.argv else None))
