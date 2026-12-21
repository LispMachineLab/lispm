# SPDX-License-Identifier: AGPL-3.0-or-later
"""Exercise real subprocess lifecycle, refusal, reopen and bounded recovery."""
import asyncio as a
import os
import sys
import tempfile
from pathlib import Path

sys.path.insert(0, str(Path(__file__).resolve().parent))

from session_control import Session
from launch import stop_child, ROOT, Host, create_pool
from client import IPCClient, IPCError
from session_control import SERVICE

async def exercise(root, filesystem=False, native=False):
    desktop_role = "desktop" if native else "viewer"
    children = []
    async def spawn(role, restore):
        # A disposable batch Emacs only. Never target the user's live editor.
        code = """(progn
          (when (equal (getenv "TEST_REFUSE") "1")
            (advice-add 'save-buffers-kill-emacs :override #'ignore))
          (iv-session-start (getenv "TEST_ROLE"))
          (while t (accept-process-output nil .05)))"""
        env = dict(os.environ, HOME=str(root), LISPM_LDS_ENDPOINT=str(root/"current"),
                   TEST_ROLE=role, TEST_REFUSE="1" if role=="editor" and not children else "0")
        p = await a.create_subprocess_exec("emacs", "-Q", "--batch", "-l",
                    str(ROOT/"runtime/lds/session.el"), "--eval", code, env=env)
        children.append(p)
        return p
    peers = {r: await spawn(r, False) for r in ("editor","applications",desktop_role)}
    session = Session(root, spawn, peers)
    async def wait(predicate):
        for _ in range(150):
            await session.step()
            if predicate():
                return
            await a.sleep(.05)
        raise AssertionError("session transition timed out")
    host = control = monitor = None
    async def request(method):
        if not filesystem:
            return session.command(method)
        for _ in range(100):
            client = IPCClient((root/"current").read_text(), client="org.lispm.session-test")
            try:
                await client.connect(timeout=1)
                if not (await client.discover(SERVICE))["services"]:
                    continue
                return await client.call(SERVICE, method, {}, timeout_ms=1800)
            except (OSError, IPCError, a.TimeoutError):
                if method != "status":
                    # Never retry an uncertain mutation.
                    raise
            finally:
                await client.close()
                await a.sleep(.05)
        raise AssertionError("session service not registered")
    try:
        if filesystem:
            create_pool(root)
            host = Host(root, native=native)
            await host.start()
            monitor = a.create_task(host.monitor())
            control = a.create_task(session.register(root/"current"))
            await request("status")
        old = peers["editor"]
        other = peers[desktop_role].pid
        await request("shutdown")
        await wait(lambda: session.intent is None)
        assert old.returncode is None and peers[desktop_role].pid == other
        old.kill()
        await old.wait()
        await session.step()
        assert not session.closed and peers[desktop_role].returncode is None
        # Exercise real application code while no primary exists.
        apps = await a.create_subprocess_exec("sh", "runtime/lds/test_apps.sh", cwd=ROOT)
        assert await a.wait_for(apps.wait(), 45) == 0
        assert peers["editor"] is old and old.returncode is not None
        print("PASS standalone application operations after editor death")
        if filesystem:
            old_host = host.child
            old_host.kill()
            await old_host.wait()
            for _ in range(150):
                if host.ready > 1:
                    break
                await a.sleep(.1)
            else:
                raise AssertionError("broker not restarted")
            await request("status")
        assert (await request("editor.open"))["accepted"]
        await wait(lambda: peers["editor"] is not old)
        assert peers["editor"].returncode is None
        reopened = peers["editor"]
        (root/"shutdown-editor").write_text("clean-close")
        await wait(lambda: reopened.returncode is not None)
        assert reopened.returncode == 0 and not session.closed
        assert (await request("editor.open"))["accepted"]
        await wait(lambda: peers["editor"] is not reopened)
        assert peers[desktop_role].pid == other
        print("PASS normal editor exit and second reopen")
        app_host = peers["applications"]
        app_host.kill()
        await app_host.wait()
        await wait(lambda: peers["applications"] is not app_host)
        assert peers[desktop_role].pid == other
        await request("shutdown")
        await wait(lambda: session.closed)
        assert all(p.returncode == 0 for p in peers.values())
        print("PASS batch refusal, editor crash/reopen, app host restart, cooperative shutdown",
              "filesystem+broker recovery" if filesystem else "no filesystem IPC")
    finally:
        for task in (control, monitor):
            if task:
                task.cancel()
                await a.gather(task, return_exceptions=True)
        if host:
            await host.close()
        for p in children:
            await stop_child(p)

if __name__ == "__main__":
    with tempfile.TemporaryDirectory(dir="/tmp") as folder:
        a.run(exercise(Path(folder), "--filesystem" in sys.argv, "--native" in sys.argv))
