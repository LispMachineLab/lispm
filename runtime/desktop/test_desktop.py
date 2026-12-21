# SPDX-License-Identifier: AGPL-3.0-or-later
"""Tests of the independent LispM Desktop core service.

The desktop policy runs in its own SBCL process on the Unified IPC broker.
These tests exercise it only through IPC, including while a disposable
Emacs editor process is suspended.
"""
import asyncio as a
import os
import signal
import subprocess
import sys
import tempfile
import time
import unittest
from pathlib import Path

ROOT = Path(__file__).resolve().parents[2]
IPC = ROOT / "runtime/ipc"
sys.path.insert(0, str(IPC))
from protocol import (INVALID_REQUEST, NOT_FOUND, SATURATED, STALE,  # noqa: E402
                      UNKNOWN_METHOD)
from client import IPCClient, IPCError  # noqa: E402
from broker import Broker  # noqa: E402

KERNEL = ROOT / "runtime/kernel/build/lispm-kernel"
DESKTOP = ROOT / "runtime/desktop/desktop-service.lisp"


class Stack:
    def __init__(self):
        self.tmp = tempfile.TemporaryDirectory(prefix="lispm-desktop-")
        self.socket = str(Path(self.tmp.name) / "broker.sock")
        self.state = str(Path(self.tmp.name) / "desktop-state.json")
        self.broker = Broker(KERNEL, enable_rmr=False)
        self.task = None
        self.desktop = None

    async def start(self):
        self.task = a.create_task(self.broker.run_socket(self.socket, announce=False))
        deadline = time.monotonic() + 5
        while not getattr(self.broker, "_stop_event", None):
            if self.task.done():
                await self.task
            if time.monotonic() > deadline:
                raise RuntimeError("broker socket did not appear")
            await a.sleep(0.01)
        await self.start_desktop()

    async def start_desktop(self):
        self.desktop = await a.create_subprocess_exec(
            "sbcl", "--non-interactive", "--no-sysinit", "--no-userinit",
            "--load", str(DESKTOP), "--", "--broker", self.socket,
            "--state-file", self.state,
            stdout=a.subprocess.PIPE, stderr=a.subprocess.PIPE)
        await self.wait_service("org.lispm.desktop", registered=True)

    async def stop_desktop(self):
        if self.desktop is not None and self.desktop.returncode is None:
            self.desktop.terminate()
            try:
                await a.wait_for(self.desktop.wait(), 3)
            except a.TimeoutError:
                self.desktop.kill()
                await self.desktop.wait()
        self.desktop = None

    async def wait_service(self, name, registered=True, timeout=10):
        probe = await self.client("org.lispm.test.probe")
        try:
            deadline = time.monotonic() + timeout
            while True:
                try:
                    services = (await probe.discover())["services"]
                    names = [s["name"] for s in services]
                    if (name in names) == registered:
                        return
                except IPCError:
                    pass
                if time.monotonic() > deadline:
                    raise RuntimeError(
                        "service %s never became registered=%s" % (name, registered))
                await a.sleep(0.05)
        finally:
            await probe.close()

    async def client(self, name="org.lispm.test.desktop"):
        c = IPCClient(self.socket, client=name)
        await c.connect()
        return c

    async def stop(self):
        await self.stop_desktop()
        if self.task is not None:
            await self.broker.stop()
            await a.wait_for(self.task, 5)
        self.tmp.cleanup()


async def wait_event(queue, name, timeout=2):
    deadline = time.monotonic() + timeout
    while True:
        remaining = deadline - time.monotonic()
        if remaining <= 0:
            raise a.TimeoutError()
        row = await a.wait_for(queue.get(), remaining)
        if row.get("event") == name:
            return row


class DesktopTests(unittest.IsolatedAsyncioTestCase):
    async def asyncSetUp(self):
        self.stack = Stack()
        await self.stack.start()

    async def asyncTearDown(self):
        await self.stack.stop()

    async def test_desktop_state_windows_menus_and_fencing(self):
        c = await self.stack.client()
        try:
            await c.subscribe(["desktop.*"])
            events = c.event_queue("desktop.*")
            status = await c.call("org.lispm.desktop", "desktop.status")
            self.assertEqual(status["service"], "org.lispm.desktop")
            self.assertEqual(status["windows"], 0)
            attached = await c.call("org.lispm.desktop", "session.attach",
                                    {"session": "org.lispm.emacs.test"})
            self.assertEqual(attached["epoch"], 2)
            self.assertEqual(attached["snapshot"]["windows"], [])
            epoch = attached["epoch"]
            reg = await c.call("org.lispm.desktop", "app.register", {
                "id": "org.lispm.finder", "name": "Finder", "version": "1.0.0"})
            self.assertEqual(reg["app"]["id"], "org.lispm.finder")
            launched = await c.call("org.lispm.desktop", "app.launch", {
                "id": "org.lispm.finder", "name": "Finder", "epoch": epoch})
            self.assertTrue(launched["launch_requested"])
            self.assertEqual(launched["focused"], launched["window"]["id"])
            win = launched["window"]["id"]
            ev = await wait_event(events, "desktop.launch")
            self.assertEqual(ev["data"]["event"], "launch-requested")
            # a second launch of a single-instance app focuses the old window
            again = await c.call("org.lispm.desktop", "app.launch", {
                "id": "org.lispm.finder", "single_instance": True})
            self.assertTrue(again["existing"])
            self.assertEqual(again["window"]["id"], win)
            # open a second application window and move it
            opened = await c.call("org.lispm.desktop", "window.open", {
                "app": "org.lispm.stickies", "title": "Stickies",
                "x": 100, "y": 120, "width": 300, "height": 200})
            win2 = opened["window"]["id"]
            self.assertEqual(opened["focused"], win2)
            moved = await c.call("org.lispm.desktop", "window.configure", {
                "id": win2, "x": 40, "y": 60, "width": 320, "height": 240})
            self.assertEqual(moved["window"]["x"], 40)
            self.assertEqual(moved["window"]["width"], 320)
            zoomed = await c.call("org.lispm.desktop", "window.zoom", {"id": win2})
            self.assertEqual(zoomed["window"]["state"], "zoomed")
            restored = await c.call("org.lispm.desktop", "window.zoom", {"id": win2})
            self.assertEqual(restored["window"]["state"], "normal")
            self.assertEqual(restored["window"]["x"], 40)
            minimized = await c.call("org.lispm.desktop", "window.minimize",
                                     {"id": win2})
            self.assertEqual(minimized["window"]["state"], "minimized")
            self.assertNotEqual(minimized["focused"], win2)
            focused = await c.call("org.lispm.desktop", "window.focus", {"id": win2})
            self.assertEqual(focused["focused"], win2)
            listing = await c.call("org.lispm.desktop", "window.list")
            self.assertEqual(len(listing["windows"]), 2)
            # menus are Lisp data and commands act on desktop state
            menu = await c.call("org.lispm.desktop", "menu.get")
            ids = [m["id"] for m in menu["menu"]["menus"]]
            self.assertEqual(ids, ["apple", "file", "edit", "view",
                                   "special", "window", "help"])
            newwin = await c.call("org.lispm.desktop", "menu.invoke",
                                  {"menu": "file", "item": "new-window"})
            self.assertEqual(newwin["action"], "new-window")
            self.assertEqual(newwin["result"]["window"]["app"], "org.lispm.finder")
            win3 = newwin["result"]["window"]["id"]
            focus3 = await c.call("org.lispm.desktop", "menu.invoke",
                                  {"menu": "window", "item": win3})
            self.assertEqual(focus3["action"], "focus-window")
            self.assertEqual(focus3["focused"], win3)
            trash = await c.call("org.lispm.desktop", "menu.invoke",
                                 {"menu": "special", "item": "empty-trash"})
            self.assertEqual(trash["action"], "dispatch")
            cascade = await c.call("org.lispm.desktop", "desktop.command",
                                   {"name": "cascade"})
            self.assertEqual(cascade["arranged"], 3)
            tile = await c.call("org.lispm.desktop", "desktop.command",
                                {"name": "tile", "width": 900, "height": 600})
            self.assertEqual(tile["arranged"], 3)
            cycle = await c.call("org.lispm.desktop", "desktop.command",
                                 {"name": "cycle-focus"})
            self.assertIn("focused", cycle)
            # stale epoch fencing
            with self.assertRaises(IPCError) as ctx:
                await c.call("org.lispm.desktop", "window.open",
                             {"app": "org.lispm.finder", "epoch": epoch - 1})
            self.assertEqual(ctx.exception.code, STALE)
            self.assertTrue(ctx.exception.retryable)
            # structured errors
            with self.assertRaises(IPCError) as ctx:
                await c.call("org.lispm.desktop", "window.focus", {"id": "missing"})
            self.assertEqual(ctx.exception.code, NOT_FOUND)
            with self.assertRaises(IPCError) as ctx:
                await c.call("org.lispm.desktop", "app.register", {"id": "Bad ID"})
            self.assertEqual(ctx.exception.code, INVALID_REQUEST)
            with self.assertRaises(IPCError) as ctx:
                await c.call("org.lispm.desktop", "no.such.method")
            self.assertEqual(ctx.exception.code, UNKNOWN_METHOD)
            # close windows and app
            closed = await c.call("org.lispm.desktop", "window.close", {"id": win3})
            self.assertEqual(closed["closed"], win3)
            appclosed = await c.call("org.lispm.desktop", "app.close",
                                     {"id": "org.lispm.finder"})
            self.assertTrue(appclosed["closed"])
            apps = await c.call("org.lispm.desktop", "app.list")
            finder = [x for x in apps["apps"] if x["id"] == "org.lispm.finder"][0]
            self.assertFalse(finder["running"])
        finally:
            await c.close()

    async def test_independent_operations_while_emacs_is_suspended(self):
        # A disposable editor process, not the user's editor.
        editor = await a.create_subprocess_exec(
            "emacs", "-Q", "--batch", "--eval", "(sleep-for 60)",
            stdout=a.subprocess.DEVNULL, stderr=a.subprocess.DEVNULL)
        c = await self.stack.client("org.lispm.test.suspended")
        try:
            await a.sleep(0.3)
            editor.send_signal(signal.SIGSTOP)
            await a.sleep(0.1)
            attached = await c.call("org.lispm.desktop", "session.attach",
                                    {"session": "org.lispm.emacs.suspended"})
            epoch = attached["epoch"]
            launched = await c.call("org.lispm.desktop", "app.launch", {
                "id": "org.lispm.finder", "name": "Finder", "epoch": epoch})
            win = launched["window"]["id"]
            moved = await c.call("org.lispm.desktop", "window.configure", {
                "id": win, "x": 12, "y": 24, "width": 400, "height": 300})
            self.assertEqual(moved["window"]["x"], 12)
            focused = await c.call("org.lispm.desktop", "window.focus", {"id": win})
            self.assertEqual(focused["focused"], win)
            listing = await c.call("org.lispm.desktop", "window.list")
            self.assertEqual(len(listing["windows"]), 1)
            closed = await c.call("org.lispm.desktop", "window.close", {"id": win})
            self.assertEqual(closed["closed"], win)
            # the editor is still stopped: desktop operations did not need it
            self.assertIsNone(editor.returncode)
            self.assertEqual(editor.send_signal(0), None)
        finally:
            try:
                editor.send_signal(signal.SIGCONT)
            except ProcessLookupError:
                pass
            if editor.returncode is None:
                editor.terminate()
                try:
                    await a.wait_for(editor.wait(), 3)
                except a.TimeoutError:
                    editor.kill()
                    await editor.wait()
            await c.close()

    async def test_state_recovery_after_desktop_restart(self):
        c = await self.stack.client("org.lispm.test.recovery")
        try:
            attached = await c.call("org.lispm.desktop", "session.attach",
                                    {"session": "org.lispm.emacs.recovery"})
            launched = await c.call("org.lispm.desktop", "app.launch", {
                "id": "org.lispm.finder", "name": "Finder"})
            win = launched["window"]["id"]
            await c.call("org.lispm.desktop", "window.configure", {
                "id": win, "x": 77, "y": 88, "width": 333, "height": 222})
            before = await c.call("org.lispm.desktop", "desktop.state.sync")
            self.assertTrue(Path(self.stack.state).exists())
            await self.stack.stop_desktop()
            await self.stack.wait_service("org.lispm.desktop", registered=False)
            await self.stack.start_desktop()
            after = await c.call("org.lispm.desktop", "desktop.state.sync")
            self.assertEqual(after["revision"], before["revision"])
            self.assertEqual(after["epoch"], before["epoch"])
            windows = {w["id"]: w for w in after["windows"]}
            self.assertIn(win, windows)
            self.assertEqual(windows[win]["x"], 77)
            self.assertEqual(windows[win]["width"], 333)
            self.assertEqual(after["focused_window"], win)
            # the restarted service still accepts commands
            moved = await c.call("org.lispm.desktop", "window.configure", {
                "id": win, "x": 5, "y": 6})
            self.assertEqual(moved["window"]["x"], 5)
        finally:
            await c.close()

    async def test_window_limit_is_bounded(self):
        c = await self.stack.client("org.lispm.test.limit")
        try:
            await c.call("org.lispm.desktop", "session.attach",
                         {"session": "org.lispm.emacs.limit"})
            for i in range(260):
                try:
                    await c.call("org.lispm.desktop", "window.open", {
                        "app": "org.lispm.finder", "title": "W%d" % i})
                except IPCError as err:
                    self.assertEqual(err.code, SATURATED)
                    break
            else:
                self.fail("window limit was not enforced")
        finally:
            await c.close()


if __name__ == "__main__":
    unittest.main(verbosity=2)
