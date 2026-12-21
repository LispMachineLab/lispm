# SPDX-License-Identifier: AGPL-3.0-or-later
"""Supervise a private retained surface alongside the original LispM process."""
import asyncio as a
import os
from pathlib import Path
import sys
import signal
import tempfile
import time

HERE = Path(__file__).resolve().parent
ROOT = HERE.parents[1]
# Isolated Python (-I) does not add the script directory to sys.path.
# Resolve both trusted module directories relative to this entry point.
sys.path[:0] = [str(HERE), str(HERE.parent / "ipc")]
from budget import create_pool, sample
from private import PrivateSession
from broker import Broker
from client import IPCError
from session_control import Session

from retained import Retained, LDS, stop_child


class Host:
    def __init__(self, root, probe=False, native=False):
        self.root = root
        self.probe = probe
        self.native = native
        self.child = None
        self.generation = self.ready = 0
        self.attempts = []

    async def start(self):
        now = time.monotonic()
        self.attempts = [t for t in self.attempts if now - t < 60]
        if len(self.attempts) >= 4:
            raise RuntimeError("IPC host restart budget exhausted")
        self.attempts.append(now)
        self.generation += 1
        await stop_child(self.child)
        args = [sys.executable, "-IB", str(HERE / "host.py"), str(self.root), str(self.generation)]
        if self.probe:
            args.append("--probe")
        if self.native:
            args.append("--native")
        self.child = await a.create_subprocess_exec(*args)
        ready = self.root / "current"
        for _ in range(250):
            if self.child.returncode is not None:
                raise RuntimeError("IPC host failed before readiness")
            if ready.exists() and ready.read_text() == str(self.root / ("host%d.sock" % self.generation)):
                self.ready = self.generation
                return
            await a.sleep(.05)
        raise TimeoutError("IPC readiness")

    async def monitor(self):
        while True:
            await a.sleep(.5)
            pulse = self.root / "heartbeat"
            if self.child.returncode is not None or (pulse.exists() and time.time()-pulse.stat().st_mtime > 15):
                try:
                    await self.start()
                except (RuntimeError, OSError, TimeoutError):
                    if len(self.attempts) >= 4:
                        raise
                    await stop_child(self.child)
                    await a.sleep(.5)

    async def close(self):
        await stop_child(self.child)


def application_environment(env):
    paths = [ROOT / sub for sub in ("runtime/kernel/lisp", "sdk", "runtime/auth", "agent/lisp",
                                     "desktop/lisp", "builtin/finder", "builtin/stickies")]
    paths.append(Path(env.get("BROWSER_SRC", "~/.lispm/sys/lispm-browser/lisp")).expanduser())
    cache = Path(env.get("LISPM_DEPS", "~/.lispm/user/elpa")).expanduser()
    if cache.is_dir():
        paths.extend(sorted(p for p in cache.iterdir() if p.is_dir()))
    return dict(env, EMACSLOADPATH=":".join(map(str, paths)) + ":",
                LISPM_IV_ROLE="applications")


async def restart_peer(child, starts, command, env):
    if child.returncode in (None, 0):
        return child
    now = time.monotonic()
    starts[:] = [t for t in starts if now - t < 60]
    if len(starts) >= 3:
        return child
    starts.append(now)
    await a.sleep(.25 * 2 ** len(starts))
    return await a.create_subprocess_exec(*command, env=dict(env, LISPM_LDS_RESTORE="1"), cwd=ROOT)


def application_command(gui):
    # -Q skips early-init.el. NS must see visibility before creating its frame.
    return [gui, "--init-directory", str(HERE/"host-init"), "--no-site-file",
            "--no-site-lisp", "--no-splash", "--load", str(HERE/"app-host.el")]


async def launch(root, test=None):
    gui = os.getenv("LISPM_EMACS", "/Applications/Emacs.app/Contents/MacOS/Emacs")
    pool = create_pool(root)
    service = Retained(workers=True) if test else Host(root, native=True)
    if test:
        service.hub.broker.pool = pool
    endpoint = root / ("desktop.sock" if test else "current")
    viewer = editor = task = applications = None
    env = dict(os.environ, LISPM_LDS_ENDPOINT=str(endpoint), LISPM_LDS="0",
               LISPM_IV_ROOT=str(ROOT), LISPM_IV_POOL=pool, LISPM_IV_ROLE="primary")
    # Do not inherit the old retained projection switch from a caller.
    env.pop("LISPM_SERVICE_DESKTOP", None)
    try:
        try:
            if test:
                await service.start(endpoint)
                await service.start_desktop(root / "desktop.json")
            else:
                await service.start()
        except (OSError, RuntimeError, a.TimeoutError, IPCError) as exc:
            if test:
                raise
            print("Supervised LispM failed to initialize:", exc, file=sys.stderr)
            print("For explicit compatibility mode: LISPM_LDS=0 sh 'Start LispM.command'", file=sys.stderr)
            return 1
        task = a.create_task(service.monitor())
        args = [gui, "--init-directory", str(ROOT / "desktop"),
                "--load", str(HERE.parent / "iv/heartbeat.el"), "--load", str(HERE / "editor.el")]
        view = [gui, "-Q", "--no-splash", "--load", str(HERE / "viewer.el")]
        if test:
            env.update(LISPM_LDS_TEST=str(root))
            args = [gui, "-Q", "--load", str(HERE / "fixture.el"), "--load", str(HERE / "editor.el")]
            view.extend(["--load", str(HERE / "fixture.el")])
        if not test:
            # One upstream desktop runtime, no retained presentation client.
            view = [gui, "--init-directory", str(ROOT / "desktop"),
                    "--load", str(HERE / "native-desktop.el")]
            args = [gui, "-Q", "--no-splash", "--load", str(HERE / "primary.el")]
        env["LISPM_SHARED_APPS"] = "1"
        app_env = application_environment(env)
        app_cmd = application_command(gui)
        log_dir = Path(os.getenv("LISPM_APP_HOME", Path.home()/".lispm/user"))/"Logs"
        async def start_peer(role, command, child_env):
            if role != "applications" or test:
                return await a.create_subprocess_exec(*command, env=child_env, cwd=ROOT)
            log_dir.mkdir(parents=True, exist_ok=True, mode=0o700)
            log = log_dir/"application-host.log"
            if log.exists() and log.stat().st_size > 2097152:
                log.replace(log.with_suffix(".previous"))
            with os.fdopen(os.open(log, os.O_WRONLY|os.O_CREAT|os.O_APPEND|os.O_NOFOLLOW, 0o600), "ab") as output:
                return await a.create_subprocess_exec(*command, env=child_env, cwd=ROOT,
                    stdout=output, stderr=a.subprocess.STDOUT)
        async def initial(role, command, child_env):
            try:
                return await start_peer(role, command, child_env)
            except OSError as err:
                if test:
                    raise
                print(role, "start failed; session retained:", err, file=sys.stderr)
                return None
        applications = await initial("applications", app_cmd, app_env)
        editor = (None if not test and os.getenv("LISPM_EDITOR") != "auto"
                  else await initial("editor", args, env))
        paths = [ROOT / sub for sub in ("sdk", "builtin/finder")]
        viewer_env = dict(env, EMACSLOADPATH=":".join(map(str, paths)) + ":" +
                          env.get("EMACSLOADPATH", ""))
        desktop_role = "viewer" if test else "desktop"
        if not test:
            viewer_env = dict(env, LISPM_IV_ROLE="primary")
        viewer = await initial(desktop_role, view, viewer_env)
        if test:
            await test(root, editor, viewer, service)
            return 0
        commands = {"editor": (args, env), desktop_role: (view, viewer_env),
                    "applications": (app_cmd, app_env)}
        commands["textedit"] = ([gui, "-Q", "--no-splash", "--load", str(HERE/"esl/isolated.el")],
                                dict(app_env, LISPM_IV_ROLE="applications"))
        async def spawn(role, restore):
            cmd, child_env = commands[role]
            return await start_peer(role, cmd,
                dict(child_env, LISPM_LDS_RESTORE="1") if restore else child_env)
        session = Session(root, spawn, dict(editor=editor, applications=applications, textedit=None, **{desktop_role: viewer}))
        control = a.create_task(session.register(endpoint))
        loop = a.get_running_loop()
        for sig in (signal.SIGTERM, signal.SIGINT):
            loop.add_signal_handler(sig, session.command, "shutdown")
        print("Original desktop session:", root, "\nM-x iv-editor-open / iv-system-shutdown", flush=True)
        try:
            while not session.closed:
                await session.step()
                if task and task.done():
                    try:
                        await task
                    except Exception as err:
                        print("LDS degraded (document owners retained):", err, file=sys.stderr)
                    task = None
                await a.sleep(.2)
        finally:
            control.cancel()
            await a.gather(control, return_exceptions=True)
            for sig in (signal.SIGTERM, signal.SIGINT):
                loop.remove_signal_handler(sig)
        return 0
    finally:
        if test:
            await stop_child(applications)
            await stop_child(editor)
            await stop_child(viewer)
        if task:
            task.cancel()
            await a.gather(task, return_exceptions=True)
        await service.close()


if __name__ == "__main__":
    if sys.argv[1:] == ["--check"]:
        print("LDS launcher imports OK")
        sys.exit(0)
    if sys.argv[1:]:
        sys.exit("usage: launch.py [--check]")
    with tempfile.TemporaryDirectory(prefix="lds-", dir="/tmp") as folder:
        sys.exit(a.run(launch(Path(folder))))
