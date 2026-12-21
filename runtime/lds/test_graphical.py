# SPDX-License-Identifier: AGPL-3.0-or-later
"""Suspend only a fresh graphical fixture. No running user editor is targeted."""
import asyncio as a
import json
import os
from pathlib import Path
import signal
import subprocess
import sys
import tempfile
import time

sys.path.insert(0, str(Path(__file__).resolve().parent))
from launch import launch
from app_link import SERVICE
from app_memory import tree
from test_retained import fixture_env
from scene import unpack


async def exercise(root, editor, viewer, service):
    async def wait(role, predicate, timeout=10):
        end = time.monotonic() + timeout
        row = {}
        while time.monotonic() < end:
            if editor.returncode is not None or viewer.returncode is not None:
                raise RuntimeError("GUI process exited")
            path = root / role
            if path.exists():
                row = json.loads(path.read_text())
                if row["visible"] and predicate(row):
                    return row
            await a.sleep(.08)
        raise TimeoutError((role, row))

    def stopped():
        state = subprocess.check_output(["/bin/ps", "-o", "state=", "-p", str(editor.pid)],
                                        text=True, timeout=3)
        return "T" in state

    def key(name):
        (root / "new").write_text(name)
        (root / "new").replace(root / "key")

    (root / "probe").mkdir()
    e = await wait("editor", lambda r: r["online"] and r["intact"], 30)
    v = await wait("viewer", lambda r: r["online"] and r["hash"], 30)
    if e["pid"] != editor.pid or v["pid"] != viewer.pid or editor.pid == viewer.pid:
        raise RuntimeError("Refusing to signal a PID outside the two direct GUI children")
    try:
        editor.send_signal(signal.SIGSTOP)
        await a.sleep(.2)
        if not stopped():
            raise RuntimeError("SIGSTOP unconfirmed")
        start = time.monotonic()
        await wait("viewer", lambda r: not r["online"])
        frozen = (root / "editor").read_bytes()
        print("GUI fixture RSS (KiB, summed)", tree(os.getpid()))
        key_id = "org.lispm.stickies"
        accepted = await service.control.call(SERVICE, "open", {"id": key_id})
        if not accepted["accepted"]:
            raise RuntimeError("Stickies request rejected")
        for _ in range(100):
            snapshot = await service.control.call(SERVICE, "list", {})
            if key_id in snapshot["running"]:
                break
            await a.sleep(.08)
        else:
            raise RuntimeError("Stickies did not show a note")
        key("next")
        home = await wait("viewer", lambda r: r["selected"] == "home" and r["hash"] != v["hash"])
        key("open")
        await wait("viewer", lambda r: r["finder"] and not r["online"])
        key("navigate")
        await wait("viewer", lambda r: r["navigate"])
        pong = await service.control.call("org.lispm.rmr", "echo", {"value": 42})
        if "elapsed_ms" not in pong:
            raise RuntimeError("RMR unavailable")
        await service.checkpoint()
        drawing = unpack(next(iter(service.saved.values()))["blob"])
        for target in ("editor", "home"):
            box = next(icon[1] for icon in drawing["icons"] if icon[0] == target)
            key("click %d %d" % ((box[0]+box[2])//2, (box[1]+box[3])//2))
            report = await wait("viewer", lambda r: r["selected"] == target)
            print("synthetic mouse to forced redisplay ms", report["redraw"])
            if target == "editor":
                key("open")
                await wait("viewer", lambda r: r["reason"] == "unavailable")
        await a.sleep(max(0, start + 30 - time.monotonic()))
        service.hub.children["lds"].kill()
        restored = await wait("viewer", lambda r: r["scene"] != home["scene"] and
                              r["hash"] == home["hash"] and r["draws"] > home["draws"])
        key("next")
        changed = await wait("viewer", lambda r: r["selected"] == "editor" and
                             r["hash"] != restored["hash"] and not r["online"])
        await a.sleep(max(0, start + 60 - time.monotonic()))
        await wait("viewer", lambda r: r["tick"] > changed["tick"] and not r["online"])
        if not stopped() or (root / "editor").read_bytes() != frozen:
            raise RuntimeError("editor suspension interrupted")
        duration = time.monotonic() - start
    finally:
        if editor.returncode is None:
            editor.send_signal(signal.SIGCONT)
    await wait("viewer", lambda r: r["online"])
    await wait("editor", lambda r: r["selected"] == "editor" and r["intact"])
    await a.sleep(1)
    if json.loads((root / "editor").read_text())["opens"]:
        raise RuntimeError("offline open replayed")
    key("open")
    await wait("editor", lambda r: r["opens"] == 1 and r["intact"])
    print("Graphical suspension %.3fs, redraw, LDS recovery, resume and activation passed" % duration)


if __name__ == "__main__":
    with tempfile.TemporaryDirectory(dir="/tmp") as tmp:
        os.environ.update(fixture_env(tmp))
        a.run(launch(Path(tmp), test=exercise))
