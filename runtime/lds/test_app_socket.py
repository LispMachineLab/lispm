# SPDX-License-Identifier: AGPL-3.0-or-later
"""Real filesystem listener, real host subprocess and stock IPC adapter."""
import asyncio as a
import os
from pathlib import Path
import tempfile
import sys
sys.path.insert(0, str(Path(__file__).resolve().parent))
from launch import Retained, application_environment, restart_peer, ROOT, stop_child
from app_link import SERVICE
from client import IPCError


async def exercise(root):
    system = Retained(workers=True)
    endpoint = root / "applications.sock"
    env = application_environment(dict(os.environ, HOME=str(root), LISPM_APP_HOME=str(root),
                                        LISPM_LDS_ENDPOINT=str(endpoint)))
    cmd = ["emacs", "-Q", "--batch", "-l", "runtime/lds/app-host.el", "--eval",
           '(while (not (file-exists-p "~/finish")) (accept-process-output nil .05))']
    proc = None
    key = "org.lispm.stickies"
    async def expect(keys):
        for _ in range(100):
            try:
                if (await system.control.call(SERVICE, "list", {}, timeout_ms=500))["running"] == keys:
                    return
            except IPCError:
                pass
            await a.sleep(.08)
        raise AssertionError(keys)
    try:
        await system.start(endpoint)
        await system.start_desktop(root / "desktop.json")
        proc = await a.create_subprocess_exec(*cmd, env=env, cwd=ROOT)
        await expect([])
        assert (await system.control.call(SERVICE, "open", {"id": key}))["accepted"]
        await expect([key])
        proc.kill()
        await proc.wait()
        proc = await restart_peer(proc, [], cmd, env)
        await expect([])
        assert "elapsed_ms" in await system.control.call("org.lispm.rmr", "echo", {"value": 42})
        (root / "finish").touch()
        assert await a.wait_for(proc.wait(), 5) == 0
    finally:
        await stop_child(proc)
        await system.close()
    assert not endpoint.exists()


if __name__ == "__main__":
    with tempfile.TemporaryDirectory(dir="/tmp") as tmp:
        a.run(exercise(Path(tmp)))
