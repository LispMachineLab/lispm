# SPDX-License-Identifier: AGPL-3.0-or-later
"""Non-graphical control experiment. Socketpair only, no GUI claim."""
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
from launch import Retained, LDS, ROOT
from scene import pack, unpack
from test_retained import fixture_env


async def trial(tmp):
    service = Retained(workers=True)
    editor = monitor = client = None
    folder = Path(tmp)
    from budget import create_pool
    service.hub.broker.pool = create_pool(folder)
    try:
        await service.start()
        await service.start_desktop(folder / "state.json")
        monitor = a.create_task(service.monitor())
        client = await service.hub.client("org.lispm.pause")
        editor = subprocess.Popen(["emacs", "-Q", "--batch", "-l", "lispm-desktop",
            "-l", "runtime/lds/export.el", "--eval", """
(progn (lispm-desktop-set-look 'platinum)
  (with-temp-file "~/drawing.tmp" (insert (json-serialize (lispm-lds-scene 1024 720) :null-object nil)))
  (rename-file "~/drawing.tmp" "~/drawing")
  (while (not (file-exists-p "~/resume")) (with-temp-file "~/alive" (insert (format "%s" (float-time)))) (sleep-for .1))
  (princ "resumed"))
"""], cwd=ROOT, env=fixture_env(tmp))
        for _ in range(200):
            if (folder / "alive").exists():
                break
            if editor.poll() is not None:
                raise RuntimeError("editor exited early")
            await a.sleep(.05)
        data = json.loads((folder / "drawing").read_text())
        async def call(op, **args):
            return await client.call(LDS, "scene." + op, args, timeout_ms=2000)
        state = await call("install", blob=pack(data))
        editor.send_signal(signal.SIGSTOP)
        await a.sleep(.2)
        pid, status = os.waitpid(editor.pid, os.WUNTRACED | os.WNOHANG)
        assert pid == editor.pid and os.WIFSTOPPED(status)
        stamp = (folder / "alive").read_bytes()
        start = time.monotonic()
        app_trial = await a.create_subprocess_exec("sh", "runtime/lds/test_apps.sh",
            cwd=ROOT, env=dict(os.environ, LISPM_IV_POOL=service.hub.broker.pool))
        samples = []
        for i in range(60):
            if i in (3, 45):
                answer = await client.call("org.lispm.rmr", "echo", {"value": 42})
                assert "elapsed_ms" in answer
                print("worker echo", i, answer, flush=True)
            if i == 8:
                app = await client.call("org.lispm.desktop", "app.launch",
                                        {"id": "org.lispm.finder", "name": "Finder"})
                assert app["launch_requested"]
                # Run the actual Finder in an isolated second Elisp event loop.
                (folder / "probe").mkdir()
                child = await a.create_subprocess_exec("emacs", "-Q", "--batch", "-l", "lispm-finder",
                    "--eval", """
(with-current-buffer (lispm-finder--buffer)
  (lispm-finder--go "~")
  (unless (assoc "probe" lispm-finder--items) (error "folder listing"))
  (lispm-finder--select "probe")
  (lispm-finder-open)
  (unless (equal lispm-finder--directory (expand-file-name "~/probe/")) (error "open"))
  (lispm-finder-new-folder "created")
  (lispm-finder-rename "renamed")
  (unless (file-directory-p (expand-file-name "~/probe/renamed")) (error "rename"))
  (lispm-finder-back)
  (unless (equal lispm-finder--directory (expand-file-name "~/")) (error "back")))
""", env=fixture_env(tmp), cwd=ROOT)
                try:
                    assert await a.wait_for(child.wait(), 8) == 0
                finally:
                    if child.returncode is None:
                        child.kill()
                        await child.wait()
                print("Finder open, create, rename and back passed", flush=True)
            if i == 15:
                before = time.monotonic()
                old_app = service.hub.children["desktop"]
                old_app.kill()
                for _ in range(100):
                    await a.sleep(.05)
                    if (service.hub.children.get("desktop") is not old_app and
                            "org.lispm.desktop" in service.hub.broker.services):
                        break
                apps = await client.call("org.lispm.desktop", "app.list", {})
                assert any(x["id"] == "org.lispm.finder" for x in apps["apps"])
                print("Desktop service recovery ms", (time.monotonic()-before)*1000, flush=True)
            if i == 30:
                before = time.monotonic()
                old = state["scene"]
                service.hub.children["lds"].kill()
                for _ in range(100):
                    if monitor.done():
                        await monitor
                    if service.snapshot.get("scene") != old:
                        break
                    await a.sleep(.05)
                restored = await call("poll")
                assert restored["scene"] != old and restored["selected"] == state["selected"]
                state = restored
                print("LDS recovery ms", (time.monotonic()-before)*1000, flush=True)
            t = time.monotonic()
            state = await call("input", action="next", scene=state["scene"], sequence=state["sequence"])
            row = await call("poll")
            assert state["accepted"] and row["selected"] == state["selected"]
            assert unpack(row["svg"]).startswith("<svg")
            samples.append((time.monotonic()-t)*1000)
            if i == 5:
                state = await call("input", action="open", scene=state["scene"], sequence=state["sequence"])
                assert not state["accepted"] and state["reason"] == "unavailable"
            await a.sleep(max(0, start+i+1-time.monotonic()))
        assert await a.wait_for(app_trial.wait(), 5) == 0
        assert (folder / "alive").read_bytes() == stamp and editor.poll() is None
        elapsed = time.monotonic()-start
        (folder / "resume").touch()
        editor.send_signal(signal.SIGCONT)
        assert editor.wait(timeout=5) == 0
        assert (await call("pulse", scene=state["scene"]))["command"] is None
        print("\nBatch/socketpair %.3fs, 60 input + poll + SVG decode p50/p95/p99 ms" % elapsed,
              [round(sorted(samples)[i], 3) for i in (29, 56, 59)])
    finally:
        if editor and editor.returncode is None:
            editor.send_signal(signal.SIGCONT)
            editor.kill()
            editor.wait(timeout=5)
        if monitor:
            monitor.cancel()
            await a.gather(monitor, return_exceptions=True)
        if client:
            await client.close()
        await service.close()


if __name__ == "__main__":
    with tempfile.TemporaryDirectory(dir="/tmp") as tmp:
        a.run(trial(tmp))
