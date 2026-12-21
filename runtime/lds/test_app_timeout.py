# SPDX-License-Identifier: AGPL-3.0-or-later
"""Application handoff timeout and late acknowledgement, private IPC only."""
import asyncio as a
import json
import sys
import tempfile
from pathlib import Path
sys.path.insert(0, str(Path(__file__).resolve().parent))
from launch import Retained
from app_link import application_service, SERVICE

async def test(root):
    svc = Retained()
    task = owner = None
    incoming = a.StreamReader()
    outgoing = a.Queue(maxsize=4)
    try:
        await svc.start()
        await svc.start_desktop(root/"desktop.json")
        owner = await svc.hub.client("org.lispm.apps", role="service")
        task = a.create_task(application_service(owner, incoming, outgoing.put_nowait))
        for _ in range(100):
            if SERVICE in svc.hub.broker.services:
                break
            await a.sleep(.02)
        first = a.create_task(svc.control.call(SERVICE, "open", {"id":"org.lispm.stickies"}, timeout_ms=3000))
        old = await a.wait_for(outgoing.get(), 1)
        result = await first
        assert result == {"accepted": False, "unknown": True}, result
        second = a.create_task(svc.control.call(SERVICE, "open", {"id":"org.lispm.chooser"}, timeout_ms=3000))
        new = await a.wait_for(outgoing.get(), 1)
        assert old["token"] != new["token"]
        incoming.feed_data((json.dumps({"accepted":True,"token":old["token"]})+"\n").encode())
        await a.sleep(.1)
        assert not second.done(), "late reply completed a different request"
        incoming.feed_data((json.dumps({"accepted":True,"token":new["token"]})+"\n").encode())
        assert (await second)["accepted"]
        print("PASS app timeout releases slot; stale ack rejected (private socketpair)")
    finally:
        if task:
            task.cancel()
            await a.gather(task, return_exceptions=True)
        if owner:
            await owner.close()
        await svc.close()

if __name__ == "__main__":
    with tempfile.TemporaryDirectory(dir="/tmp") as folder:
        a.run(test(Path(folder)))
