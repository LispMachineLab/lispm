# SPDX-License-Identifier: AGPL-3.0-or-later
"""Serialized service timing through SBCL, LDS and primitive decoding."""
import asyncio as a
import json
import math
from pathlib import Path
import sys
import time
sys.path.insert(0,str(Path(__file__).resolve().parent))
from desktop_runtime import Control, Retained, HERE, stop_child

async def trial():
    start=time.perf_counter_ns
    c=Control()
    c.desktop=True
    c.svc=Retained(workers=True)
    c.cl=None
    t=start()
    try:
        await c.svc.start()
        await c.start_owner()
        await c.handle("size 1 1024 720")
        startup=(start()-t)/1e6
        times=[]
        for i in range(105):
            t=start()
            packet=await c.handle("key 1 125 0")
            elapsed=(start()-t)/1e6
            assert next(r for r in packet[1] if len(r)==7 and r[5]=="Home")[4]==(0 if i%2 else 0xffffff)
            if i>=5: times.append(elapsed)
        t=start()
        child=c.svc.hub.children["lds"]
        child.kill()
        await child.wait()
        assert await c.handle("key 1 125 0")
        recovery=(start()-t)/1e6
    finally:
        t=start()
        await stop_child(c.cl)
        await c.svc.close()
    print(json.dumps(dict(start_ms=startup,recover_ms=recovery,stop_ms=(start()-t)/1e6,
        decode_ms=times,percentiles_ms=[sorted(times)[math.ceil(p*len(times))-1] for p in (.5,.95,.99)],
        serial_per_second=1000*len(times)/sum(times))))

for _ in range(3):
    a.run(trial())
