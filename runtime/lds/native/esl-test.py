# SPDX-License-Identifier: AGPL-3.0-or-later
import asyncio as a
import hashlib
from unittest.mock import patch
from pathlib import Path
import tempfile,signal,os
import sys
base=Path(__file__).resolve().parents[1]
sys.path[:0]=[str(base),str(base/"esl")]
from retained import Retained
from backend import Backend
from lsi import edit

async def test(root):
    svc=Retained(workers=True)
    backend=Backend(svc.hub)
    try:
        await svc.start()
        path=root/"owned.txt"
        path.write_text("")
        changes=[]
        await svc.control.subscribe("esl.changed")
        svc.control.on_event("esl.changed",lambda d,r: changes.append(d))
        assert Backend.capabilities()["available"] and backend.worker is None
        original=os.environ["PATH"]
        try:
            os.environ["PATH"]=str(root)
            try: await backend.start(root,path)
            except FileNotFoundError: pass
            else: raise AssertionError("ESL started without Emacs")
        finally: os.environ["PATH"]=original
        identity=await backend.start(root,path)
        async def op(rev,kind,*args):
            return await edit(svc.control,identity["application"],identity["runtime"],
                              identity["capability"],identity["document"],rev,kind,*args)
        rev=(await op(None,"info"))["state"]["revision"]
        new=(await op(rev,"insert",0,"ภาษาไทย"))["state"]["revision"]
        assert changes, "missing change notification"
        assert "error" in await op(rev,"insert",0,"stale")
        assert (await op(new,"read",0,7))["value"]=="ภาษาไทย"
        assert (await op(new,"cursor",3))["state"]["cursor"]==3
        assert "state" in await op(new,"select",1,4)
        new=(await op(new,"undo"))["state"]["revision"]
        new=(await op(new,"redo"))["state"]["revision"]
        assert next(root.glob("*.esl-recovery")).read_text()=="ภาษาไทย"
        assert "error" in await op(new,"save",str(root/"forged"))
        assert not (root/"forged").exists()
        saved=await op(new,"save"); assert "state" in saved,saved
        assert path.read_text()=="ภาษาไทย"
        backend.worker.kill()
        await backend.worker.wait()
        await backend.close()
        old=identity
        identity=await backend.start(root,path)
        assert identity["runtime"]!=old["runtime"]
        revision=(await op(None,"info"))["state"]["revision"]
        assert (await op(revision,"read",0,7))["value"]=="ภาษาไทย"
        other=await svc.hub.client("org.lispm.second")
        try:
            async def delegated(cap):
                return await edit(other,identity["application"],identity["runtime"],cap,
                                  identity["document"],revision,"read",0,7)
            assert (await delegated("wrong"))["error"]=="unauthorized"
            assert (await delegated(identity["capability"]))["value"]=="ภาษาไทย"
        finally: await other.close()
        revision=(await op(revision,"insert",7,"!"))["state"]["revision"]
        backend.worker.kill()
        await backend.worker.wait()
        assert any(f.read_text()=="ภาษาไทย!" for f in root.glob("*.esl-recovery"))
        assert path.read_text()=="ภาษาไทย"
        assert (await op(revision,"save"))["error"]=="reopen-required"
        await backend.close()
        for cancel in (False,True):
            identity=await backend.start(root,path)
            revision=(await op(None,"info"))["state"]["revision"]
            revision=(await op(revision,"insert",7,"?"))["state"]["revision"]
            worker=backend.worker
            worker.send_signal(signal.SIGSTOP)
            try:
                await a.sleep(.04)
                task=a.create_task(op(revision,"save"))
                for _ in range(100):
                    if backend.active: break
                    await a.sleep(.005)
                assert backend.active
                if cancel:
                    backend.active.cancel()
                    await a.sleep(.03)
                worker.kill()
                await worker.wait()
                if cancel:
                    await a.gather(task,return_exceptions=True)
                else: assert (await task)["error"]=="unknown"
                assert backend.uncertain
                assert (await op(revision,"save"))["error"]=="reopen-required"
                assert path.read_text()=="ภาษาไทย"
            finally:
                if worker.returncode is None: worker.kill()
                await backend.close()
        # Test-only advice exits after the real atomic save and before esl-answer.
        spawn=a.create_subprocess_exec
        async def crash_after_save(exe,*args,**opts):
            return await spawn(exe,*args[:2],"--eval",
                "(advice-add 'esl-save :after (lambda (&rest _) (kill-emacs 86)))",
                *args[2:],**opts)
        with patch.object(a,"create_subprocess_exec",crash_after_save):
            identity=await backend.start(root,path)
        revision=(await op(None,"info"))["state"]["revision"]
        revision=(await op(revision,"insert",7,"+"))["state"]["revision"]
        assert (await op(revision,"save"))["error"]=="unknown"
        assert path.read_text()=="ภาษาไทย+"
        assert (await op(revision,"save"))["error"]=="reopen-required"
        await backend.close()
        old=identity
        identity=await backend.start(root,path)
        state=(await op(None,"info"))["state"]
        assert identity["runtime"]!=old["runtime"]
        assert state["persistedSHA256"]==hashlib.sha256("ภาษาไทย+".encode()).hexdigest()
        assert (await op(state["revision"],"read",0,8))["value"]=="ภาษาไทย+"
        await backend.close()
        print("PASS post-commit pre-reply fault, fresh grant and verified persisted SHA256")
        print("PASS missing executable, delegated/denied, unsaved crash, stopped save disconnect and cancellation")
        assert "elapsed_ms" in await svc.control.call("org.lispm.rmr","echo",{"value":1})
        print("PASS change notification, selection, undo/redo, authorized save, crash reopen")
        print("PASS optional ESL, Thai insert/read, stale rejection, recovery file, RMR after exit")
    finally:
        await backend.close()
        await svc.close()

with tempfile.TemporaryDirectory() as folder:
    a.run(test(Path(folder)))
