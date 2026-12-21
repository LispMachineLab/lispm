# SPDX-License-Identifier: AGPL-3.0-or-later
"""Private IPC echo jobs. Run against a separately supplied source root."""
import asyncio as a
import time,sys,json,math
from pathlib import Path
sys.path.insert(0,str(Path(sys.argv[1]).resolve()/"runtime/lds"))
from launch import Retained

async def main():
    svc=Retained(workers=True)
    try:
        await svc.start()
        for trial in range(5):
            values=[]
            for i in range(550):
                t=time.perf_counter_ns()
                res=await svc.control.call("org.lispm.rmr","echo",{"value":i})
                assert "elapsed_ms" in res
                if i>=50: values.append((time.perf_counter_ns()-t)/1e6)
            print(json.dumps(dict(jobs_s=500000/sum(values),p95=sorted(values)[474],ms=values)))
    finally:
        await svc.close()

a.run(main())
