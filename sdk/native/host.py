# SPDX-License-Identifier: AGPL-3.0-or-later
"""Adapter from supervised application stdio to the private native session."""

import asyncio as a
from collections import OrderedDict
import contextlib
import os
from pathlib import Path
import sys
import tempfile
import uuid
import time
from collections import deque

ROOT = Path(__file__).resolve().parents[2]
sys.path[:0] = [
    str(ROOT / p) for p in ("runtime/launch", "runtime/lds/native", "runtime/lds/esl")
]
import lapp
from desktop_runtime import (
    Control,
    Retained,
    LDS,
    pack,
    stop_child,
    supervise,
    create_pool,
)
from backend import Backend
from broker import RMR_SERVICE as R
from client import IPCError
from services import Services, grant, IDS, registry as grant_registry

# All SDK applications receive the same low-privilege policy. The manifest
# can remove rights, never authorize native exec, registration or system ops.
PUBLIC = {"task.submit", "task.cancel", "task.status", "stats", "window", "editor"}


class Owner:
    def __init__(self, c, row, offset):
        self.c = c
        self.row = row
        self.offset = offset
        self.windows = {}
        self.events = a.Queue(128)
        self.jobs = OrderedDict()
        self.work = set()
        self.client = self.child = None
        self.grants = PUBLIC.intersection(row["capabilities"]) | grant(row)
        self.services = Services(self)
        self.dirty=False
        self.menu_label = None
        self.next_tick = 0
        self.editor = Backend(c.svc.hub, "org.lispm.esl." + uuid.uuid4().hex)
        self.editor_lock = a.Lock()
        self.last = 0
        self.busy = False
        self.kernel = 0
        self.active = set()

    def enqueue(self, line):
        if self.events.full():
            if self.child and self.child.returncode is None:
                with contextlib.suppress(ProcessLookupError):
                    self.child.terminate()
            return
        self.events.put_nowait(line)

    def notify(self, key, status, value):
        if isinstance(value, str):
            value = "x" + value[:4096].encode().hex()
        self.enqueue(f"task {key} {status} {value}")

    def spawn(self, coro):
        t = a.create_task(coro)
        self.work.add(t)
        t.add_done_callback(self.work.discard)

    async def call(self, method, **kw):
        return await self.c.svc.control.call(
            LDS, method, dict(display="frames-apps", **kw)
        )

    async def create(self, line):
        _, i, w, h, parent, title = line.split(" ", 5)
        i, w, h, parent = map(int, (i, w, h, parent))
        if (
            "window" not in self.grants
            or i in self.windows
            or not 0 < i <= 999999
            or len(self.windows) >= 7
            or not title.isprintable()
        ):
            raise ValueError("invalid window")
        sid = "sdk" + uuid.uuid4().hex[:20]
        top = self.windows[parent]["id"] if parent else None
        d = 35 * (len(self.windows) + self.offset)
        x,y=90+d,130+d
        if i==1 and self.c.prefs["remember"]:
            x,y,w,h=self.c.placement.get(self.row["id"],(x,y,w,h))
        await self.call(
            "surface.create",
            id=sid,
            title=title,
            kind="panel" if parent else "frame",
            parent=top,
            x=x,
            y=y,
            width=w,
            height=h,
            z=d + 1,
        )
        row = next(
            r for r in (await self.call("surface.list"))["surfaces"] if r["id"] == sid
        )
        self.windows[i] = dict(
            id=sid, incarnation=row["incarnation"], parent=parent, art=None, initial=row
        )
        self.c.owners[sid] = (self, i)

    async def destroy(self, i):
        for child in list(self.windows):
            if child in self.windows and self.windows[child]["parent"] == i:
                self.enqueue(f"close {child} 0 0")
                await self.destroy(child)
        win = self.windows.pop(i)
        self.c.owners.pop(win["id"], None)
        await self.call(
            "surface.destroy",
            surface=win["id"],
            incarnation=win["incarnation"],
            releaseScene=True,
        )

    async def configure(self, line):
        _, num, op, x, y = line.split()
        i, x, y = map(int, (num, x, y))
        win = self.windows[i]
        target = dict(surface=win["id"], incarnation=win["incarnation"])
        if op == "focus":
            await self.call(
                "input.dispatch", event=dict(kind="focus", surface=win["id"])
            )
        elif op == "close":
            self.enqueue(f"close {i} 0 0")
        elif op == "workspace":
            row = next(
                r
                for r in (await self.call("surface.list"))["surfaces"]
                if r["id"] == win["id"]
            )
            if x not in self.c.synced_space[1]:
                raise ValueError("missing workspace")
            await self.call(
                "display.workspace",
                action="move",
                workspace=x,
                revision=row["revision"],
                **target,
            )
        else:
            change = {
                "size": dict(width=x, height=y),
                "move": dict(x=x, y=y),
                "min": dict(minimized=True),
                "restore": dict(minimized=False),
                "show": dict(visible=True),
                "hide": dict(visible=False),
            }[op]
            await self.call("surface.configure", **target, **change)
            if op == "size":
                self.enqueue(f"size {i} {x} {y}")

    async def frame(self, line):
        _, num, svg = line.split(" ", 2)
        win = self.windows.get(int(num))
        if not win or win["art"] == svg:
            return
        import xml.etree.ElementTree as ET

        if "<!" in svg or len(svg) > 131072:
            raise ValueError("invalid drawing")
        root = ET.fromstring(svg)
        ops, _ = self.c.decode(pack(svg))
        if (
            not ops
            or len(ops) > 4096
            or any(
                len(r) == 6
                or any(type(k) != int or abs(k) > 65536 for k in r[:4])
                or not 0 <= r[4] <= 0xFFFFFF
                or (len(r) == 7 and not 1 <= r[2] <= 128)
                for r in ops
            )
        ):
            raise ValueError("invalid primitives")
        blob = pack(
            dict(
                width=int(root.get("width")),
                height=int(root.get("height")),
                prefix=svg,
                suffix="",
                icons=[],
                steps=[[None, None]],
            )
        )
        await self.call("scene.install", surface=win["id"], blob=blob)
        win["art"] = svg

    async def poll(self, key, task):
        cursor = 0
        previous = "submitted"
        try:
            while True:
                if not task["terminal"] and task["state"] != previous:
                    previous = task["state"]
                    self.notify(key, previous, 0)
                for event in task["events"][cursor:]:
                    if event["sequence"] != cursor:
                        raise ValueError("sequence")
                    self.notify(key, "progress", event["value"])
                    cursor += 1
                if task["terminal"]:
                    self.notify(
                        key,
                        task["state"],
                        task["result"] if task["result"] is not None else task["error"],
                    )
                    break
                await a.sleep(0.035)
                task = await self.client.call(R, "task.status", dict(task=task["task"]))
        except (IPCError, OSError, ValueError, RuntimeError):
            self.notify(key, "unknown", "disconnected")
        finally:
            self.active.discard(key)

    async def editor_call(self, args):
        if "editor" not in self.grants:
            raise PermissionError("editor")
        op = args[0]
        base = Path(self.row["support"])
        path = base / "Document.txt"
        if op == "close":
            await self.editor.close()
            return "closed"
        if op in ("open", "recover"):
            await self.editor.close()
            if not path.exists():
                with path.open("x"):
                    pass
            self.identity = await self.editor.start(base, path)
            self.revision = None
            op = "info"
        if self.editor.worker is None:
            raise ValueError("open first")
        params = []
        if op == "insert":
            params = [self.length, bytes.fromhex(args[1]).decode()]
        elif op == "read":
            params = [0, min(self.length, 4096)]
        elif op not in ("info", "save", "undo", "redo"):
            raise ValueError("editor operation")
        request = dict(
            self.identity,
            version=1,
            revision=self.revision,
            operation=op,
            args=params,
            request=uuid.uuid4().hex,
        )
        reply = await self.c.svc.control.call(
            self.editor.service, "document.edit", request, timeout_ms=2000
        )
        if "error" in reply:
            raise ValueError(reply["error"])
        self.revision = reply["state"]["revision"]
        self.length = reply["state"]["length"]
        return reply["value"] if op == "read" else self.revision

    async def auxiliary(self, key, op, args):
        try:
            if op == "!service":
                value=await self.services.invoke(args[0],[bytes.fromhex(arg[1:]).decode() for arg in args[1:]])
                if not isinstance(value,str) or len(value)>4096: raise ValueError("response limit")
            elif op == "!edit":
                async with self.editor_lock:
                    value = await self.editor_call(args)
            else:
                metrics = (await self.client.call(R, "stats"))["metrics"]
                value = "  ".join(
                    f"{k} {metrics[k]}"
                    for k in ("accepted", "queued", "active-workers", "credits")
                )
            self.notify(key, "success", value)
        except (
            IPCError,
            ValueError,
            KeyError,
            OSError,
            RuntimeError,
            IndexError,
            TypeError,
        ) as exc:
            self.notify(
                key,
                "unknown" if isinstance(exc, (IPCError, OSError)) else "failed",
                str(exc)[:240] or type(exc).__name__,
            )

    async def command(self, line):
        op, num, *args = line.split()
        key = int(num)
        if op == "!cancel":
            if key in self.active:
                await self.client.call(R, "task.cancel", dict(task=self.jobs[key]))
            return
        if not self.last < key < 2**53 or len(self.work) >= 16:
            raise ValueError("request limit")
        self.last = key
        if op in ("!edit", "!stats", "!service"):
            self.spawn(self.auxiliary(key, op, args))
            return
        if op != "!submit":
            raise ValueError("operation")
        job, value, chunks, cost, priority, ttl, kind, parent, *deps = args
        try:
            body = dict(
                job=job,
                value=int(value),
                chunks=int(chunks),
                cost=int(cost),
                priority=int(priority),
                ttl=int(ttl),
                workload=kind,
                sequence=key,
                epoch=self.kernel,
                dependencies=[self.jobs[int(dep)] for dep in deps],
            )
            if int(parent):
                body["parent"] = self.jobs[int(parent)]
            task = await self.client.call(R, "task.submit", body, timeout_ms=1000)
        except KeyError:
            self.notify(key, "rejected", "dependency")
            return
        except IPCError as exc:
            self.notify(
                key,
                "unknown"
                if exc.code in ("lost", "timeout", "disconnected")
                else "rejected",
                exc.code,
            )
            return
        self.jobs[key] = task["task"]
        if len(self.jobs) > 256:
            del self.jobs[next(k for k in self.jobs if k not in self.active)]
        self.active.add(key)
        self.spawn(self.poll(key, task))

    async def exchange(self, line):
        self.child.stdin.write((line + "\n").encode())
        await self.child.stdin.drain()
        for _ in range(64):
            data = await self.child.stdout.readline()
            if not data:
                raise RuntimeError("application exited")
            msg = data.decode().rstrip("\n")
            if msg == "!end":
                return
            if msg in ("!dirty 0","!dirty 1"):
                self.dirty=msg.endswith("1")
            elif msg.startswith("!menu ") and 6<len(msg)<=32 and msg.isprintable():
                self.menu_label=msg[6:]
            elif msg.startswith("!frame "):
                async with self.c.surface_lock:
                    await self.frame(msg)
            elif msg.startswith("!window "):
                async with self.c.surface_lock:
                    await self.create(msg)
            elif msg.startswith("!window-op "):
                async with self.c.surface_lock:
                    await self.configure(msg)
            else:
                await self.command(msg)
        raise ValueError("command burst")

    async def run(self):
        try:
            key = self.row["id"]
            worker = None
            if "worker" in self.row["capabilities"] and self.c.workers:
                path = Path(self.row["path"]) / "Contents/Executables/worker.lisp"
                if not path.is_file() or path.is_symlink():
                    raise ValueError("missing worker")
                worker = str(path)
                self.grants.add("worker")
            self.client = await self.c.svc.hub.application(
                key, self.grants, worker=worker
            )
            info = await self.client.call(R, "task.discover")
            if info["version"] != 1:
                raise ValueError("service version")
            self.kernel = info["epoch"]
            self.child = await a.create_subprocess_exec(
                sys.executable,
                "-IB",
                lapp.__file__,
                "run",
                key,
                self.row["digest"],
                "--sdk-stdio",
                stdin=-1,
                stdout=-1,
                limit=160000,
            )
            self.enqueue("start " + " ".join(sorted(self.grants)))
            while True:
                broker = self.c.svc.hub.broker
                if broker.epoch != self.kernel and broker.rmr_state == "online":
                    fresh = await self.client.call(R, "task.discover")
                    self.kernel = fresh["epoch"]
                    self.enqueue(f"recovered {self.kernel}")
                if "timer" in self.grants and time.monotonic()>=self.next_tick and not self.events.qsize():
                    self.next_tick=time.monotonic()+.25
                    self.enqueue("tick")
                try:
                    line = await a.wait_for(self.events.get(), 0.25)
                except a.TimeoutError:
                    if self.child.returncode is not None:
                        raise RuntimeError("application lost")
                    continue
                self.busy = True
                if line.startswith("close "):
                    i = int(line.split()[1])
                    if i==1 and self.dirty:
                        line="review"
                        self.c.activate_key=key
                    elif i in self.windows:
                        async with self.c.surface_lock:
                            await self.destroy(i)
                await a.wait_for(self.exchange(line), 3)
                self.busy = False
                if getattr(self,"pending_location",None) and self.windows:
                    self.enqueue("location "+self.pending_location)
                    self.pending_location=None
                if not self.windows:
                    break
        finally:
            for job in list(self.work):
                job.cancel()
            await a.gather(*self.work, return_exceptions=True)
            if self.client:
                await self.client.close()
            await self.services.close()
            await self.editor.close()
            for i in reversed(list(self.windows)):
                with contextlib.suppress(IPCError, KeyError):
                    async with self.c.surface_lock:
                        await self.destroy(i)
            if self.child:
                self.child.stdin.close()
                with contextlib.suppress(a.TimeoutError):
                    await a.wait_for(self.child.wait(), 0.6)
                await stop_child(self.child)


async def session(keys, check=None, workers=False):
    c = Control()
    c.desktop = True
    c.workers = workers
    c.svc = Retained(workers=True)
    c.cl = None
    c.owners = {}
    c.running = {}
    c.diagnostics = deque(maxlen=128)
    # Only the supervisor selects the grant. Tests never inherit host storage.
    if check is None:
        import pwd
        c.document_root=Path(pwd.getpwuid(os.getuid()).pw_dir).resolve(strict=True)
        profile=lapp.ROOT.resolve()
        if profile==c.document_root or (c.document_root in profile.parents and
                not profile.relative_to(c.document_root).parts[0].startswith(".")):
            raise PermissionError("Keep LISPM_APP_HOME outside visible Home folders")
    else:
        # Fixtures must stay inside the test's own temporary directory.
        c.document_root=lapp.ROOT/"Host Fixture"
        c.document_root.mkdir(mode=0o700,parents=True,exist_ok=True)
    c.gen1=bool(grant_registry())
    tasks = []
    desktop = None

    def route(sid, event):
        if sid not in c.owners:
            return
        owner, i = c.owners[sid]
        if owner.windows[i]["incarnation"] != event.get("incarnation"):
            return
        owner.enqueue(
            f"{event['phase']} {i} {int(event.get('x', 0))} {int(event.get('y', 0))}"
        )

    c.resized = lambda row, x, y: route(row["id"], dict(row, phase="size", x=x, y=y))

    def receive(data, _):
        if data.get("display") == "frames-apps" and "phase" in data.get("event", {}):
            route(data["target"], data["event"])

    async def launch_app(key):
        if key in c.running: raise ValueError("already running")
        if len(c.running)>=12: raise ValueError("application limit")
        with lapp.locked():
            row=lapp.operation("prepare",key)
            if row["runtime"]!="sbcl" or row["services"]: raise ValueError("SDK application required")
            if check:
                scratch=Path(pool)/key
                scratch.mkdir(mode=0o700,exist_ok=True)
                row["support"]=str(scratch)
        owner=Owner(c,row,len(c.running))
        task=a.create_task(owner.run())
        c.running[key]=(owner,task)
        tasks.append(task)
        c.diagnostics.append("launch "+key)
        def ended(t):
            c.running.pop(key,None)
            if t.cancelled(): return
            error=t.exception()
            c.diagnostics.append(("failed " if error else "closed ")+key)
        task.add_done_callback(ended)
        return owner,task
    def terminate_app(key):
        owner,task=c.running[key]
        for i in reversed(list(owner.windows)): owner.enqueue(f"close {i} 0 0")
    async def launch_essential(index):
        if not -2<=index<len(IDS): return
        key=list(IDS)[max(0,index)]
        def activate(owner):
            if index<0:
                owner.pending_location="trash" if index==-2 else "home"
                if owner.windows:
                    owner.enqueue("location "+owner.pending_location)
                    owner.pending_location=None
            c.activate_key=key
        if key in c.running:
            activate(c.running[key][0])
            return
        try:
            with lapp.locked():
                row=lapp.operation("prepare",key)
                if grant_registry().get(key)!=row["digest"]: raise ValueError("essential bundle not authorized")
            owner,_=await launch_app(key)
            activate(owner)
        except (ValueError, OSError, RuntimeError) as exc:
            c.diagnostics.append("Launch refused: "+key+" "+str(exc))
    async def restore_apps():
        # Rebind the surviving application processes to fresh LDS incarnations.
        focus=None
        for sid,(owner,i) in list(c.owners.items()):
            row=getattr(c,"last_windows",{}).get(sid)
            win=owner.windows.get(i)
            if not win: continue
            row=row or win["initial"]
            fields={k:row[k] for k in ("id","title","kind","parent","x","y","width","height","z")}
            await owner.call("surface.create",**fields)
            fresh=next(x for x in (await owner.call("surface.list"))["surfaces"] if x["id"]==sid)
            win["incarnation"]=fresh["incarnation"]
            target=dict(surface=sid,incarnation=win["incarnation"])
            if not row["parent"] and row["workspace"]!=c.synced_space[0]:
                await owner.call("display.workspace",action="move",workspace=row["workspace"],
                                 revision=fresh["revision"],**target)
            await owner.call("surface.configure",minimized=row["minimized"],shaded=row["shaded"],
                             visible=row.get("mapped",True),**target)
            art=win["art"]
            win["art"]=None
            if art: await owner.frame(f"!frame {i} {art}")
            if row["focused"]: focus=(owner,sid)
        if focus: await focus[0].call("input.dispatch",event=dict(kind="focus",surface=focus[1]))
    c.restore_apps=restore_apps
    c.launch_essential=launch_essential
    c.launch_app=launch_app
    c.terminate_app=terminate_app
    with tempfile.TemporaryDirectory() as pool:
        c.svc.hub.broker.pool = create_pool(pool)
        import json
        c.prefs={"background":"Iris","remember":True,"shade":True,"revision":0}
        c.placement={}
        state_dir=lapp.ROOT/"Preferences"
        for file in ("desktop-v1.json","placement-v1.json"):
            path=state_dir/file
            try:
                if path.is_symlink() or path.stat().st_size>16384: continue
                values=json.loads(path.read_text())
                if not isinstance(values,dict): continue
                if file=="desktop-v1.json":
                    if (values.get("background") in ("Iris","Slate","Pine")
                        and all(type(values.get(k)) is bool for k in ("shade","remember"))
                        and type(values.get("revision")) is int):
                        c.prefs.update({k:values[k] for k in c.prefs})
                else:
                    for k,v in values.items():
                        if (k in IDS and isinstance(v,list) and len(v)==4
                            and all(type(n) is int and 0<=n<=8192 for n in v)
                            and v[2]>=210 and v[3]>=110): c.placement[k]=v
            except (OSError,ValueError): pass
        config=lapp.ROOT/"Preferences"/"gen1.json"
        if config.is_file() and not config.is_symlink():
            data=json.loads(config.read_text())
            credits=data.get("LISPM_APP_CREDITS",32)
            if type(credits) is int and 32<=credits<=256:
                c.svc.hub.broker.kernel_env={"LISPM_APP_CREDITS":str(credits)}
        try:
            if c.gen1 and not check:
                from profile_store import Profile
                c.profile=Profile(lapp.ROOT/"DesktopProfile")
            await c.svc.start()
            await c.start_owner()
            if c.profile:
                spaces=[entry[0] for entry in c.profile.value.get("spaces",[[1,[]]])]
                await c.workspace(spaces[c.profile.value.get("workspace",[1])[0]-1],spaces)
            else:
                await c.workspace(1, [1])
            await c.svc.control.subscribe("lds.input")
            c.svc.control.on_event("lds.input", receive)
            owners = []
            for key in keys:
                owner,task=await launch_app(key)
                owners.append(owner)
            if check:
                await check(c, owners, tasks)
            else:
                desktop = a.create_task(supervise(c, True))
                await desktop
        finally:
            for task in tasks:
                task.cancel()
            results = await a.gather(*tasks, return_exceptions=True)
            await stop_child(c.cl)
            if c.profile:
                try:
                    if c.prefs["remember"]: lapp.atomic(state_dir/"placement-v1.json",c.placement)
                finally: c.profile.close()
            await c.svc.close()
            for result in results:
                if isinstance(result, Exception):
                    raise result
