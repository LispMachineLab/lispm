# SPDX-License-Identifier: AGPL-3.0-or-later
"""Existing app adapter and actual Emacs host on inherited sockets only."""
import asyncio as a
import json
import os
from pathlib import Path
import sys
import tempfile
import time

HERE = Path(__file__).resolve().parent
sys.path.insert(0, str(HERE))
from launch import Retained, restart_peer, application_environment, stop_child, ROOT
from app_link import application_service, SERVICE, DESKTOP


async def adapter(root):
    service = Retained(workers=True)
    proc = None
    reader = a.StreamReader(limit=65536)
    transport, _ = await a.get_running_loop().connect_read_pipe(
        lambda: a.StreamReaderProtocol(reader), sys.stdin.buffer)
    try:
        await service.start()
        await service.start_desktop(root / "desktop.json")
        proc = await service.hub.client("org.lispm.apps", role="service")
        task = a.create_task(application_service(proc, reader,
            lambda row: print(json.dumps(row), flush=True)))
        client = service.control
        key = "org.lispm.stickies"
        async def check(expected):
            for _ in range(100):
                if task.done():
                    await task
                    raise RuntimeError("adapter exited")
                apps = (await client.call(DESKTOP, "app.list", {}))["apps"]
                if any(r["id"] == key and r["running"] for r in apps) == expected:
                    return
                await a.sleep(.05)
            raise RuntimeError("desktop state not reconciled")
        await a.sleep(.35)
        assert (await client.call(SERVICE, "list", {}))["running"] == ["org.lispm.esltest"]
        await check(False)
        from esl.lsi import edit
        app, runtime, cap, doc = json.loads((root/"grant").read_text())
        info = await edit(client, app, runtime, cap, doc, None, "info")
        revision = info["state"]["revision"]
        result = await edit(client, app, runtime, cap, doc, revision, "insert", 0, "ไทย")
        assert result["state"]["modified"]
        assert "error" in await edit(client, app, runtime, cap, doc, revision, "insert", 0, "replay")
        assert "error" in await edit(client, app, runtime, "invalid", doc, None, "info")
        assert "error" in await edit(client, app, runtime, cap, doc, None, "eval")
        assert (await edit(client, app, runtime, cap, doc, result["state"]["revision"], "read", 0, 3))["value"]=="ไทย"
        (root/"esl-pass").touch()
        cfg = "org.lispm.settings"
        changes = client.event_queue("settings.changed")
        await client.subscribe("settings.changed")
        before = await client.call(cfg, "settings.read", {})
        if not os.getenv("LISPM_LDS_RESTORE"):
            results = await a.gather(*(client.call(cfg,"settings.write",dict(
                version=before["version"],key="color",value=v)) for v in ("#123456","#abcdef")))
            assert sum(r.get("error")=="conflict" for r in results)==1,results
            fresh = await client.call(cfg,"settings.read",{})
            assert fresh["color"] in ("#123456","#abcdef") and fresh["version"]!=before["version"]
            notice = await a.wait_for(changes.get(), 2)
            assert notice["data"]["version"] == fresh["version"]
            (root/"expected").write_text(fresh["color"])
        else:
            assert before["color"]==(root/"expected").read_text()
        (root/"settings-ok").touch()
        assert not (await client.call(SERVICE, "open", {"id": "../x"}))["accepted"]
        assert (await client.call(SERVICE, "open", {"id": key}))["accepted"]
        await check(True)
        assert (await client.call(SERVICE, "list", {}))["running"] == ["org.lispm.esltest",key]
        assert "elapsed_ms" in await client.call("org.lispm.rmr", "echo", {"value": 1})
        (root / "seen").touch()
        await task
    finally:
        transport.close()
        if proc:
            await proc.close()
        await service.close()


async def test(root):
    env = application_environment(dict(os.environ, HOME=str(root), LISPM_APP_HOME=str(root),
                                        LISPM_LDS_ENDPOINT=str(root / "current")))
    code = """(progn
       (setq user-init-file (expand-file-name "~/init.el") custom-file (expand-file-name "~/custom.el"))
       (when (file-exists-p custom-file) (load custom-file nil t))
       (require 'esl)
       (let ((lispm-lapp-id "org.lispm.esltest") (lispm-lapp-support (expand-file-name "~/")))
         (puthash lispm-lapp-id (list :owner 1) lispm-lapp--instances)
         (let* ((token (esl-session)) (doc (esl-create token)))
           (with-temp-file "~/grant"
             (insert (json-serialize (vector lispm-lapp-id esl-runtime (esl-capability token) doc)))))
       )
       (setq iv-app-link (make-process :name "app-test" :command
         '("python3" "-IB" "runtime/lds/test_esl_ipc.py" "--adapter")
         :connection-type 'pipe :coding 'utf-8-unix :filter #'iv-app-filter
         :stderr (get-buffer-create "*errors*") :noquery t))
       (while (process-live-p iv-app-link)
         (accept-process-output nil .02)
         (when (and (lispm-stickies-running-p) (not (file-exists-p "~/saved")))
           (lispm-stickies-set-text (car (lispm-stickies-note-buffers)) "recovery")
           (lispm-stickies-save)
           (with-temp-file "~/saved" (insert "ok")))
         (when (and (getenv "LISPM_LDS_RESTORE") (lispm-stickies-running-p))
           (unless (equal "recovery" (plist-get (car (lispm-stickies-notes)) :text))
             (error "Lost persisted note"))
           (with-temp-file "~/restored" (insert "ok"))))
       (princ (with-current-buffer "*errors*" (buffer-string))))"""
    cmd = ["emacs", "-Q", "--batch", "-l", "runtime/lds/app-host.el", "--eval", code]
    starts = []
    proc = await a.create_subprocess_exec(*cmd, cwd=ROOT, env=env)
    try:
        for i in range(2):
            for _ in range(200):
                if proc.returncode is not None:
                    raise AssertionError("host exited")
                if (root / "seen").exists() and (root / ("restored" if i else "saved")).exists():
                    break
                await a.sleep(.05)
            else:
                raise AssertionError("no app state")
            (root / "seen").unlink()
            if not i:
                proc.kill()
                await proc.wait()
                start = time.monotonic()
                proc = await restart_peer(proc, starts, cmd, env)
        assert (root/"esl-pass").exists()
        print("PASS settings concurrent writes, stale conflict, durable recovery")
        print("PASS shared host restart and fresh explicit open ms", (time.monotonic()-start)*1000)
        proc.kill()
        await proc.wait()
        assert await restart_peer(proc, [time.monotonic()]*3, cmd, env) is proc
    finally:
        await stop_child(proc)


if __name__ == "__main__":
    if "--adapter" in sys.argv:
        a.run(adapter(Path.home()))
    else:
        with tempfile.TemporaryDirectory(dir="/tmp") as folder:
            a.run(test(Path(folder)))
