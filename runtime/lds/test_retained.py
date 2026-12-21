# SPDX-License-Identifier: AGPL-3.0-or-later
"""Real exported desktop, supervised LDS, inherited IPC. No filesystem listener."""
import asyncio as a
import hashlib
import json
import os
from pathlib import Path
import shutil
import subprocess
import sys
import tempfile
import unittest

HERE = Path(__file__).resolve().parent
sys.path.insert(0, str(HERE))
from launch import Retained, ROOT, LDS
from scene import Scene, pack, unpack


def fixture_env(directory):
    env = dict(os.environ, HOME=directory, LISPM_APP_HOME=directory, LDS_OUT=directory)
    paths = [ROOT / d for d in ("runtime/kernel/lisp", "sdk", "runtime/auth", "agent/lisp",
                                "desktop/lisp", "builtin/finder", "builtin/stickies")]
    paths += [Path(env["BROWSER_SRC"])] + [p for p in Path(env["LISPM_DEPS"]).iterdir() if p.is_dir()]
    env["EMACSLOADPATH"] = ":".join(map(str, paths)) + ":"
    return env


def export(directory):
    env = fixture_env(directory)
    subprocess.run(["emacs", "-Q", "--batch", "-l", str(HERE / "test_peers.el"),
                    "-f", "ert-run-tests-batch-and-exit"], check=True, env=env, cwd=ROOT, timeout=30)
    subprocess.run(["emacs", "-Q", "--batch", "-l", "runtime/kernel/test/desktop-smoke.el",
                    "-l", str(HERE / "export.el"), "--eval", """
(progn
  (lispm-desktop-set-look 'platinum)
  (let ((dir (getenv "LDS_OUT")))
    (let ((scene (lispm-lds-scene 1024 720)))
      (with-temp-file (expand-file-name "scene.json" dir) (insert (json-serialize scene :null-object nil))))
    (with-current-buffer (lispm-desktop-buffer)
      (dolist (key '(nil home editor))
        (let* ((lispm-desktop--selected key)
               (svg (lispm-desktop--svg 1024 720)))
          (with-temp-file (expand-file-name (format "%s.svg" key) dir) (insert svg)))))))
"""], check=True, env=env, cwd=ROOT, timeout=45)


class RetainedTest(unittest.IsolatedAsyncioTestCase):
    @classmethod
    def setUpClass(cls):
        tmp = tempfile.TemporaryDirectory()
        cls.addClassCleanup(tmp.cleanup)
        export(tmp.name)
        cls.folder = Path(tmp.name)
        cls.data = json.loads((cls.folder / "scene.json").read_text())

    async def asyncSetUp(self):
        self.s = Retained()
        self.addAsyncCleanup(self.s.close)
        await self.s.start()
        self.c = await self.s.hub.client("org.lispm.viewer")
        self.addAsyncCleanup(self.c.close)
        self.state = await self.call("install", blob=pack(self.data))

    async def call(self, op, **args):
        return await self.c.call(LDS, "scene." + op, args, timeout_ms=2500)

    async def event(self, action, **args):
        self.state = await self.call("input", scene=self.state["scene"],
                                     sequence=self.state["sequence"], action=action, **args)
        return self.state

    async def test_original_svg_and_input(self):
        async def check(name):
            row = await self.call("poll")
            svg = unpack(row["svg"])
            self.assertEqual(svg, (self.folder / (name + ".svg")).read_text())
            self.assertNotIn("svg", await self.call("poll", scene=row["scene"], revision=row["revision"]))
            if shutil.which("rsvg-convert"):
                png = subprocess.check_output(["rsvg-convert"], input=svg.encode(), timeout=10)
                self.assertTrue(png.startswith(b"\x89PNG"))
                return hashlib.sha256(png).hexdigest()
        before = await check("nil")
        self.assertEqual((await self.event("next"))["selected"], "home")
        after = await check("home")
        if before:
            self.assertNotEqual(before, after)
            print("Independent PNG rasterization changed on selection")
        await self.event("next")
        await check("editor")
        _, box, _, _ = next(i for i in self.data["icons"] if i[0] == "home")
        self.assertEqual((await self.event("click", x=box[0], y=box[1]))["selected"], "home")
        self.assertIsNone((await self.event("click", x=box[2], y=box[1]))["selected"])
        self.assertEqual((await self.event("previous"))["selected"], "trash")
        self.assertIsNone((await self.event("clear"))["selected"])

    async def test_disconnect_restore_and_stale(self):
        await self.event("next")
        self.assertTrue((await self.event("open"))["accepted"])
        old = self.state["scene"]
        await self.s.checkpoint()
        self.s.hub.children["lds"].kill()
        await self.s.hub.children["lds"].wait()
        await self.s.recover()
        self.c.writer.transport.abort()
        await a.sleep(.05)
        self.assertTrue((await self.c.reconnect())["resumed"])
        new = await self.call("poll")
        self.assertNotEqual(old, new["scene"])
        self.assertEqual(new["selected"], "home")
        self.assertFalse(new["online"])
        self.assertEqual((await self.event("open"))["reason"], "stale")
        resumed = await self.call("pulse", scene=old)
        self.assertEqual(resumed["scene"], new["scene"])
        self.assertIsNone(resumed["command"])
        self.assertTrue((await self.call("pulse", scene=old))["reset"])

    async def test_expiry_and_single_delivery(self):
        await self.event("next")
        self.assertTrue((await self.event("open"))["accepted"])
        async def pulse():
            return (await self.call("pulse", scene=self.state["scene"]))["command"]
        self.assertEqual("home", await pulse())
        self.assertIsNone(await pulse())
        await self.event("open")
        await a.sleep(1.6)
        self.assertFalse((await self.event("next"))["online"])
        self.assertEqual(self.state["selected"], "editor")
        self.assertFalse((await self.event("open"))["accepted"])
        self.assertIsNone(await pulse())

    async def test_many_windows(self):
        old = self.state
        other = await self.call("install", surface="w2", blob=pack(self.data))
        await self.call("sync", keys=["main", "w2"], visible=["main", "w2"], focus="w2")
        self.assertEqual((await self.call("poll"))["scene"], other["scene"])
        self.assertEqual((await self.call("poll", surface="main"))["scene"], old["scene"])
        self.assertFalse((await self.event("next"))["accepted"])
        row = await self.call("poll", cycle=True, scene=other["scene"])
        self.assertEqual(row["scene"], old["scene"])
        await self.s.checkpoint()
        await self.s.recover()
        self.assertEqual((await self.call("catalog"))["visible"], ["main", "w2"])
        await self.call("sync", keys=["w2"], visible=[])
        self.assertTrue((await self.call("poll"))["reset"])
        self.assertEqual((await self.call("catalog"))["keys"], ["w2"])
        for _ in range(4):
            self.c.writer.transport.abort()
            await a.sleep(.05)
            self.assertTrue((await self.c.reconnect())["resumed"])
        self.assertTrue((await self.c.ping())["pong"])

    async def test_capacity_resize_and_fencing(self):
        states = {"main": self.state}
        for i in range(7):
            key = "app%d" % i
            states[key] = await self.call("install", surface=key, blob=pack(self.data))
        with self.assertRaisesRegex(Exception, "backpressure"):
            await self.call("install", surface="ninth", blob=pack(self.data))
        for k, state in states.items():
            res = await self.call("input", surface=k, scene=state["scene"], sequence=0, action="next")
            self.assertTrue(res["accepted"])
            self.assertEqual((await self.call("catalog"))["focus"], k)
            self.assertFalse((await self.call("input", surface=k, scene=state["scene"],
                                              sequence=0, action="open"))["accepted"])
        before = states["main"]["scene"]
        await self.call("install", surface="main", blob=pack(dict(self.data, width=800)))
        self.assertEqual((await self.call("poll", surface="main"))["width"], 800)
        self.assertFalse((await self.call("input", surface="main", scene=before,
                                          sequence=1, action="open"))["accepted"])
        await self.s.checkpoint()
        await self.s.recover()
        self.assertEqual(len((await self.call("catalog"))["keys"]), 8)
        for k in states:
            row = await self.call("poll", surface=k)
            self.assertFalse(row["online"])
            self.assertNotEqual(row["scene"], states[k]["scene"])

    async def test_cycle_duplicate_and_limits(self):
        import itertools
        await self.c.register("org.lispm.loop", ["loop"])
        with self.assertRaisesRegex(Exception, "conflict"):
            await self.c.call("org.lispm.loop", "loop", {})
        self.c._ids = itertools.count(500)
        await self.c.ping()
        self.c._ids = itertools.count(500)
        with self.assertRaisesRegex(Exception, "duplicate"):
            await self.c.ping()
        with self.assertRaisesRegex(Exception, "Frame too large"):
            await self.c.publish("test.big", {"data": "a" * 140000})
        self.assertFalse(self.c._pending)

    async def test_link_process(self):
        with await self.s.hub.endpoint() as peer:
            fd = peer.fileno()
            child = await a.create_subprocess_exec(
                sys.executable, "-IB", str(HERE / "link.py"), "viewer", "fd:%d" % fd,
                pass_fds=(fd,), stdin=-1, stdout=-1, limit=2200000)
        out, _ = await a.wait_for(child.communicate(b'{"method":"poll"}\n'), 6)
        self.assertEqual(child.returncode, 0)
        self.assertEqual(json.loads(out)["svg"], (self.folder / "nil.svg").read_text())

    async def test_invalid_update_is_atomic(self):
        with self.assertRaisesRegex(Exception, "invalid-request"):
            await self.call("install", blob=pack(dict(self.data, width=0)))
        self.assertEqual(self.state["scene"], (await self.call("poll"))["scene"])


if __name__ == "__main__":
    unittest.main(verbosity=2)
