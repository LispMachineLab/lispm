# SPDX-License-Identifier: AGPL-3.0-or-later
import asyncio as a
import sys,os,tempfile
from pathlib import Path
sys.path.insert(0,str(Path(__file__).resolve().parent))
from launch import Retained,LDS
from desktop_scene import install,follow_settings
from scene import unpack
async def test(root):
    s=Retained()
    refresh=None
    try:
        await s.start()
        await s.start_desktop(root/"desktop.json")
        await install(s)
        async def call(op,**args):
            return await s.control.call(LDS,"scene."+op,dict(surface="desktop",**args))
        initial=await call("poll")
        assert "<svg" in unpack(initial["svg"])
        old=dict(scene=initial["scene"],sequence=initial["sequence"])
        for name,box,*_ in unpack(s.saved["desktop"]["blob"])["icons"]:
            if name not in ("home","editor","applications","control-panels"):continue
            state=await call("poll")
            result=await call("input",scene=state["scene"],sequence=state["sequence"],
                action="double",x=(box[0]+box[2])//2,y=(box[1]+box[3])//2)
            assert result.get("desktopAction")==name,result
            print("PASS dispatch",name)
        await s.checkpoint()
        await s.recover()
        assert (await call("poll"))["selected"]==result["selected"]
        assert not (await call("input",action="open",**old))["accepted"]
        refresh=a.create_task(follow_settings(s))
        await a.sleep(.15)
        previous=(await call("poll"))["scene"]
        emitter=await s.hub.client("org.lispm.change-test")
        try:
            await emitter.publish("settings.changed",{"version":"test"})
            for _ in range(100):
                await a.sleep(.1)
                current=await call("poll")
                if current["scene"]!=previous:
                    break
            assert current["scene"]!=previous and current["selected"]==result["selected"]
            print("PASS settings notification refresh preserves selection")
        finally:
            await emitter.close()
        print("PASS cold desktop, selection recovery and stale input (private IPC)")
    finally:
        if refresh:
            refresh.cancel()
            await a.gather(refresh,return_exceptions=True)
        await s.close()
with tempfile.TemporaryDirectory() as d:
    os.environ.update(LISPM_LDS_TEST=d,HOME=d,LISPM_APP_HOME=d)
    a.run(test(Path(d)))
