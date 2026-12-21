# SPDX-License-Identifier: AGPL-3.0-or-later
"""Disposable single-line input probe. ESL owns the committed document."""
import asyncio as a
import base64
import sys
import tempfile
import time
from pathlib import Path
here=Path(__file__).resolve().parent
sys.path[:0]=[str(here),str(here.parent/"esl")]
from desktop_runtime import send_frame,Retained,stop_child
from backend import Backend
from lsi import edit

def offset(text,index):
    units=text.encode("utf-16-le")
    if not 0<=2*index<=len(units): raise ValueError("range")
    return len(units[:2*index].decode("utf-16-le"))

async def probe(root):
    svc=Retained(workers=True)
    backend=Backend(svc.hub)
    child=None
    try:
        await svc.start()
        token=await backend.start(root)
        async def op(rev,name,*args):
            res=await edit(svc.control,token["application"],token["runtime"],token["capability"],
                           token["document"],rev,name,*args)
            if "state" not in res: raise RuntimeError(res.get("error"))
            return res
        rev=(await op(None,"info"))["state"]["revision"]
        child=await a.create_subprocess_exec(str(here/"build/input-test"),*sys.argv[1:],stdin=-1,stdout=-1,limit=4096)
        text=""
        seq=0
        while True:
            line=await child.stdout.readline()
            if not line: break
            name,g,start,end,n,t,payload=line.split()
            age=time.clock_gettime_ns(time.CLOCK_MONOTONIC)-int(t)
            if name!=b"replace" or g!=b"1" or int(n)!=seq+1 or not 0<=age<750000000:
                raise ValueError("invalid or stale input")
            seq+=1
            left,right=offset(text,int(start)),offset(text,int(end))
            replace="" if payload==b"-" else base64.b64decode(payload,validate=True).decode()
            length=len(text)+len(replace)-(right-left)
            if left>right or length>256: raise ValueError("edit too large")
            state=(await op(rev,"replace",left,right,replace))["state"]
            rev=state["revision"]
            text=(await op(rev,"read",0,length))["value"]
            cursor=len(text[:state["cursor"]].encode("utf-16-le"))//2
            await a.wait_for(send_frame(child.stdin,[1,[[0,0,640,80,0xffffff],
                [12,38,18,0,0,text,"start"],[cursor,0,1,1,0]]],seq),2)
        code=await child.wait()
        if code: raise SystemExit(code)
        if len(sys.argv)>1:
            assert text=="ไทย😀"
            if "--clipboard" in sys.argv:
                assert seq==3
                print("PASS native private pasteboard copy, cut and paste roundtrip")
            print("PASS programmatic marked text, Thai and supplementary scalar via ESL and NSView")
    finally:
        await stop_child(child)
        await backend.close()
        await svc.close()

with tempfile.TemporaryDirectory() as tmp:
    a.run(probe(Path(tmp)))
