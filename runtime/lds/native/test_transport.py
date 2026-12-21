# SPDX-License-Identifier: AGPL-3.0-or-later
import asyncio as a
import subprocess as sp
import sys
import tempfile
from pathlib import Path
sys.path.insert(0,str(Path(__file__).resolve().parent))
from desktop_runtime import encode_frame,send_frame,MAX_BYTES,run,supervise

def wire(body):
    return len(body).to_bytes(4,"big")+body

def check(data,expected=b"1\n",code=0):
    p=sp.run(["build/framing-test"],input=data,stdout=sp.PIPE,timeout=8)
    assert (p.stdout,p.returncode)==(expected,code),(p.stdout,p.returncode)

canvas=[0,0,512,512,0]
packet=[1,[canvas,[2,3,12,0,0,"ไทย λ","start"]]]
first=encode_frame(packet,1)
for size in (65535,65536,65537,MAX_BYTES-1,MAX_BYTES):
    check(wire(first[4:].ljust(size)))
check(first+first+encode_frame(packet,3)+encode_frame(packet,2),b"1\n3\n")
check(encode_frame([1,[canvas]*32768],1))
for invalid in (first[:2],first[:-1],bytes(4),(MAX_BYTES+1).to_bytes(4,"big"),
                wire(b"{}"),wire(b"[true,[],1]"),wire(b"[1,[[0,0,5,5,0],[1]],1]"),wire(b"\xff")):
    check(invalid,b"",10)
for group in ([canvas]*32769, [canvas]+[[1,1,12,0,0,"X"*16384,"start"]]*129):
    try: encode_frame([1,group],1)
    except ValueError: pass
    else: raise AssertionError("oversized packet")

async def exercise(c,desktop):
    p=await a.create_subprocess_exec("build/framing-test",stdin=-1,stdout=-1)
    for part in (first[:1],first[1:4],first[4:7],first[7:]):
        p.stdin.write(part)
        await p.stdin.drain()
        await a.sleep(.02)
    p.stdin.close()
    assert await p.stdout.read()==b"1\n" and await p.wait()==0
    p=await a.create_subprocess_exec("build/framing-test",stdin=-1,stdout=-1)
    p.stdin.write(first[:3])
    assert await a.wait_for(p.wait(),5)==10
    p=await a.create_subprocess_exec(sys.executable,"-I","-c","import time;time.sleep(8)",stdin=-1)
    try:
        try:
            await a.wait_for(send_frame(p.stdin,[1,[canvas]*32768],1),.3)
        except a.TimeoutError: pass
        else: raise AssertionError("pipe did not apply backpressure")
    finally:
        p.kill()
        await p.wait()
        try: await p.stdin.wait_closed()
        except (BrokenPipeError,ConnectionResetError): pass
    print("PASS stalled header deadline and blocked writer deadline")
    with tempfile.TemporaryDirectory() as tmp:
        driver=Path(tmp)/"driver"
        driver.write_text("#!"+sys.executable+"""
import os,sys,time,signal,json,pathlib
marker=pathlib.Path(__file__).with_suffix('.seen')
print('size 1 640 480 1',time.clock_gettime_ns(time.CLOCK_MONOTONIC),flush=True)
f=sys.stdin.buffer
n=int.from_bytes(f.read(4),'big')
assert n and json.loads(f.read(n))[-1]==1
if not marker.exists():
    marker.touch()
    os.kill(os.getpid(),signal.SIGKILL)
""")
        driver.chmod(0o700)
        owner=c.cl.pid
        await a.wait_for(supervise(c,True,driver),10)
        assert c.cl.pid==owner and c.generation==1 and c.serial==1
    from scene import unpack,pack
    for i in range(8):
        item=dict(c.last_drawing,prefix=c.last_drawing["prefix"].replace("#666699",f"#{i:06X}"))
        assert unpack(c.packed(item))==item
        assert c.decode(pack(item["prefix"]))[0][0][4]==i
        assert len(c.packed_art)<=3 and len(c.drawings)<=3
    print("PASS packed artwork and decoded cache invalidation, bounded to three each")
    drawing=c.last_drawing.copy()
    drawing["prefix"]=drawing["prefix"][:-6]+'<rect x="1" y="1" width="3" height="3" fill="#000000"/>'*6000+'</svg>'
    from scene import pack
    c.state=await c.call("install",blob=pack(drawing))
    data=encode_frame(await c.frame(1),1)
    assert len(data)>65536
    check(data)
    print("PASS LDS to native reader",len(data),"bytes, bridge process restart, owner retained")

a.run(run(True,exercise))
print("PASS framing boundaries, malformed, fragmented, coalesced, sequence and limits")
