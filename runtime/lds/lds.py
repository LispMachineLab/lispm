# SPDX-License-Identifier: AGPL-3.0-or-later
"""LDS --- LispM Display System (independent display service).

This is the intermediate protocol boundary around GNU Emacs's display
implementation, not a new GUI toolkit.  GNU Emacs keeps the original
Platinum appearance, menus, icons, fonts and window presentation.  LDS
owns the display model behind that presentation:

  * display sessions and display state (surfaces, frames, focus)
  * glyph and text rendering into per-surface cell grids
  * font and image catalogs
  * graphical surfaces with z-order composition
  * invalidation and incremental frame updates (changed glyph runs)
  * input event routing to the target surface/frame
  * state synchronization and snapshots
  * reconnection (epoch fencing) and recovery from a fresh snapshot

The service runs in its own process and talks to the Unified IPC broker
only.  It never draws a native window of its own: presentation stays in
GNU Emacs's existing backend until incremental extraction of xdisp.c /
dispnew.c display primitives is possible (see ARCHITECTURE.md).

Run:  python3 -I runtime/lds/lds.py --broker /path/to/broker.sock
"""
from __future__ import annotations

import argparse
import asyncio as a
import json
import os
import re
import signal
import sys
import uuid
from pathlib import Path

ROOT = Path(__file__).resolve().parents[2]
IPC_DIR = ROOT / "runtime/ipc"
if str(IPC_DIR) not in sys.path:
    sys.path.insert(0, str(IPC_DIR))

sys.path.insert(0, str(Path(__file__).resolve().parent))
from scene import Scene
import protocol as P  # noqa: E402
from client import IPCClient, IPCError  # noqa: E402

SERVICE_NAME = "org.lispm.lds"
SERVICE_VERSION = 1
METHODS = [
    "lds.stats", "lds.info",
    "session.attach", "session.detach",
    "surface.create", "surface.configure", "surface.destroy",
    "surface.list", "frame.present", "surface.request", "surface.take",
    "display.update", "display.redisplay", "display.invalidate",
    "display.snapshot", "display.sync", "display.restore", "display.workspace",
    "input.dispatch",
    "font.register", "font.list",
    "image.register", "image.list",
]

MAX_DISPLAYS = 16
MAX_SURFACES = 64
MAX_OPS_PER_UPDATE = 512
MAX_TEXT = 8192
MAX_GLYPHS = 4096
MAX_CELLS = 250_000
MAX_PENDING_PER_DISPLAY = 32
MAX_DAMAGE_RECTS = 256
MAX_RESOURCE_BYTES = 65536
DISPLAY_RE = re.compile(r"[A-Za-z0-9][A-Za-z0-9._-]{0,95}\Z")
SURFACE_RE = re.compile(r"[A-Za-z0-9][A-Za-z0-9._-]{0,95}\Z")
COLOR_RE = re.compile(r"[#A-Za-z0-9(),. %-]{1,48}\Z")


class LDSError(Exception):
    def __init__(self, code, message, retryable=False, detail=None):
        super().__init__(message)
        self.code = code
        self.message = message
        self.retryable = retryable
        self.detail = detail

    def as_dict(self):
        return {"code": self.code, "message": self.message,
                "retryable": self.retryable, "detail": self.detail}


def _int(value, name, lo=None, hi=None):
    if type(value) is not int:
        raise LDSError(P.INVALID_REQUEST, "%s must be an integer" % name)
    if lo is not None and value < lo or hi is not None and value > hi:
        raise LDSError(P.INVALID_REQUEST, "%s out of range" % name)
    return value


def _color(value, default):
    if value is None:
        return default
    if not isinstance(value, str) or not COLOR_RE.fullmatch(value):
        raise LDSError(P.INVALID_REQUEST, "invalid color")
    return value


class Surface:
    def __init__(self, display, sid, kind, x, y, width, height, z=0,
                 visible=True, title="", parent=None):
        self.display = display
        self.id = sid
        self.kind = kind
        self.parent = parent
        self.workspace = display.workspace if sid!="root" else 0
        self.x, self.y, self.width, self.height = x, y, width, height
        self.z = z
        self.minimized=False
        self.shaded=False
        self.visible = visible
        self.title = title
        self.revision = 0
        self.damage = []
        self.incarnation = uuid.uuid4().hex
        self.destroyed = False
        self.check_cells()
        self.order = next(display.order_serial)
        self._init_grid()

    @property
    def shown(self):
        if self.minimized or not self.visible or self.workspace not in (0,self.display.workspace):
            return False
        parent=self.display.surfaces.get(self.parent)
        return not self.parent or bool(parent and parent.shown and not parent.shaded)

    @property
    def cols(self):
        return max(1, self.width // self.display.cell_width)

    @property
    def rows(self):
        return max(1, self.height // self.display.cell_height)

    def _init_grid(self):
        self.grid = [[self.display.blank() for _ in range(self.cols)]
                     for _ in range(self.rows)]

    def check_cells(self):
        if self.cols * self.rows > MAX_CELLS:
            raise LDSError(P.INVALID_REQUEST, "surface grid too large")

    def resize(self, width, height):
        cols = max(1, width // self.display.cell_width)
        rows = max(1, height // self.display.cell_height)
        if cols * rows > MAX_CELLS:
            raise LDSError(P.INVALID_REQUEST, "surface grid too large")
        self.width, self.height = width, height
        self._init_grid()
        self.damage_full()

    def damage_full(self):
        self.damage = [[0, 0, self.cols, self.rows]]

    def add_damage(self, x, y, w, h):
        if w <= 0 or h <= 0:
            return
        x0 = max(0, min(self.cols, x))
        y0 = max(0, min(self.rows, y))
        x1 = max(0, min(self.cols, x + w))
        y1 = max(0, min(self.rows, y + h))
        if x1 <= x0 or y1 <= y0:
            return
        rect = [x0, y0, x1 - x0, y1 - y0]
        if len(self.damage) < MAX_DAMAGE_RECTS:
            self.damage.append(rect)

    def pixel_damage(self):
        cw, ch = self.display.cell_width, self.display.cell_height
        return [{"x": self.x + r[0] * cw, "y": self.y + r[1] * ch,
                 "width": r[2] * cw, "height": r[3] * ch}
                for r in self.damage]

    def row_text(self):
        return ["".join(cell.get("ch", " ") for cell in row) for row in self.grid]

    def snapshot(self):
        return {"id": self.id, "workspace": self.workspace, "shaded":self.shaded, "minimized":self.minimized, "kind": self.kind, "parent": self.parent,
                "x": self.x, "y": self.y, "width": self.width,
                "height": self.height, "cols": self.cols, "rows": self.rows,
                "z": self.z, "visible": self.visible, "title": self.title,
                "revision": self.revision, "destroyed": self.destroyed,
                "text": self.row_text(),
                "grid": [[dict(cell) for cell in row] for row in self.grid]}


class Display:
    def __init__(self, did, width, height, cols, rows, cell_width, cell_height,
                 font, fg, bg, scale, title):
        self.id = did
        self.width, self.height = width, height
        self.cols, self.rows = cols, rows
        self.cell_width, self.cell_height = cell_width, cell_height
        self.font, self.fg, self.bg = font, fg, bg
        self.scale = scale
        self.title = title
        self.epoch = 1
        self.revision = 0
        self.event_seq = 0
        self.input_seq = 0
        self.workspace=1
        self.saved_focus={}
        self.focused = None
        self.detached = False
        self.lock = a.Lock()
        self.pending_ops = 0
        self.order_serial = iter(range(1, 10 ** 9))
        self.surfaces = {}
        self.damage = []
        self.composed = None          # previous composed grid
        self.last_frame = None
        self.root = Surface(self, "root", "root", 0, 0, width, height,
                            z=-1000, visible=True, title=title)
        self.surfaces["root"] = self.root
        self.root.revision = 1

    def blank(self, bg=None, fg=None):
        return {"ch": " ", "face": "default", "font": self.font,
                "fg": fg or self.fg, "bg": bg or self.bg, "surface": None}

    def surface(self, sid, required=True):
        if not isinstance(sid, str) or not SURFACE_RE.fullmatch(sid):
            raise LDSError(P.INVALID_REQUEST, "invalid surface id")
        s = self.surfaces.get(sid)
        if s is None and required:
            raise LDSError(P.NOT_FOUND, "unknown surface %s" % sid)
        if s is not None and s.destroyed and required:
            raise LDSError(P.NOT_FOUND, "surface %s was destroyed" % sid)
        return s

    def mark_damage(self, rect):
        if len(self.damage) >= MAX_DAMAGE_RECTS:
            self.damage = [{"x": 0, "y": 0, "width": self.width, "height": self.height}]
        else:
            self.damage.append(rect)

    def full_damage_rects(self):
        cw, ch = self.cell_width, self.cell_height
        out = []
        for s in self.surfaces.values():
            if s.shown and not s.destroyed:
                out.append({"x": s.x, "y": s.y, "width": s.width,
                            "height": s.height})
        return out

    def snapshot(self):
        return {
            "display": self.id, "epoch": self.epoch, "revision": self.revision,
            "width": self.width, "height": self.height,
            "cols": self.cols, "rows": self.rows,
            "cell_width": self.cell_width, "cell_height": self.cell_height,
            "scale": self.scale, "font": self.font, "fg": self.fg,
            "bg": self.bg, "title": self.title, "focused": self.focused,
            "workspace":self.workspace,"savedFocus":[list(x) for x in self.saved_focus.items()],
            "detached": self.detached,
            "surfaces": [s.snapshot() for s in self.surfaces.values()
                         if not s.destroyed],
            "composed": None if self.composed is None else {
                "revision": self.revision,
                "text": ["".join(c.get("ch", " ") for c in row)
                         for row in self.composed]},
        }


class DisplayService:
    def __init__(self, broker_socket, client_name="org.lispm.lds"):
        self.broker_socket = broker_socket
        self.client = IPCClient(broker_socket, client=client_name, role="service")
        self.surfaces = {}
        self.visible = []
        self.focus = None
        self.displays = {}
        self.fonts = {
            "default": {"name": "default", "family": "default", "size": 12,
                        "weight": "regular", "slant": "roman"},
        }
        self.images = {}
        self.started = a.get_running_loop().time()
        self.cancelled = set()
        self.tasks = {}
        self.counters = {"requests": 0, "updates": 0, "frames": 0,
                         "inputs": 0, "stale": 0, "rejected": 0,
                         "reconnects": 0, "restores": 0}

    # -- IPC plumbing -----------------------------------------------------
    async def start(self):
        await self.client.connect()
        self.client.on_event("request", self.on_request)
        self.client.on_event("cancel", self.on_cancel)
        await self.client.register(
            SERVICE_NAME, METHODS + (["scene.sync", "scene.catalog", "scene.install", "scene.checkpoint", "scene.poll", "scene.input", "scene.pulse"]
                                     if getattr(self, "retained", False) else []),
            {"kind": "display-system", "implements": ["redisplay", "glyphs",
             "surfaces", "input-routing", "state-sync"],
             "source": "GNU Emacs display intermediate boundary"})

    async def run(self):
        await self.start()
        stop = a.Event()
        loop = a.get_running_loop()
        for sig in (signal.SIGINT, signal.SIGTERM, signal.SIGHUP):
            try:
                loop.add_signal_handler(sig, stop.set)
            except NotImplementedError:
                pass
        while not stop.is_set():
            try:
                await a.wait_for(stop.wait(), 0.5)
            except a.TimeoutError:
                if self.client.reader_task.done() or self.client.writer is None or self.client.writer.is_closing():
                    break
        await self.shutdown()

    async def shutdown(self):
        try:
            if self.client.session:
                await self.client.unregister(SERVICE_NAME)
        except Exception:
            pass
        try:
            await self.client.close()
        except Exception:
            pass

    def on_cancel(self, data, raw):
        fid = data.get("id")
        if fid in self.tasks:
            self.cancelled.add(fid)

    def on_request(self, data, raw):
        fid = data.get("id")
        method = data.get("method")
        params = data.get("params") or {}
        if not P.valid_id(fid):
            return
        task = a.create_task(self.__handle_request(fid, method, params))
        self.tasks[fid] = task
        def finished(done):
            self.tasks.pop(fid, None)
            self.cancelled.discard(fid)
            if not done.cancelled():
                done.exception()
        task.add_done_callback(finished)

    async def __handle_request(self, fid, method, params):
        if fid in self.cancelled:
            return
        self.counters["requests"] += 1
        display = None
        did = params.get("display") if isinstance(params, dict) else None
        if isinstance(did, str):
            display = self.displays.get(did)
            if display is not None:
                if display.pending_ops >= MAX_PENDING_PER_DISPLAY:
                    self.counters["rejected"] += 1
                    await self._reply_error(fid, LDSError(
                        P.BACKPRESSURE, "display queue is full",
                        retryable=True, detail={"display": did}))
                    return
                display.pending_ops += 1
        try:
            result = await self.dispatch(method, params)
            if fid not in self.cancelled:
                await self.client.reply(fid, result)
        except LDSError as err:
            self.counters["rejected"] += 1
            if err.code == P.STALE:
                self.counters["stale"] += 1
            if fid not in self.cancelled:
                await self._reply_error(fid, err)
        except (KeyError, TypeError, ValueError, IndexError) as err:
            self.counters["rejected"] += 1
            if fid not in self.cancelled:
                await self._reply_error(fid, LDSError(
                    P.INVALID_REQUEST, "invalid parameters: %s" % err))
        except Exception as err:  # keep the display service alive
            self.counters["rejected"] += 1
            if fid not in self.cancelled:
                await self._reply_error(fid, LDSError(
                    P.INTERNAL, "display service error: %s" % type(err).__name__))
        finally:
            self.cancelled.discard(fid)
            if display is not None and display.pending_ops > 0:
                display.pending_ops -= 1

    async def _reply_error(self, fid, err):
        await self.client.reply(fid, error=err.as_dict())

    async def dispatch(self, method, params):
        if not isinstance(params, dict):
            raise LDSError(P.INVALID_REQUEST, "params must be an object")
        handler = getattr(self, "m_" + method.replace(".", "_"), None)
        if handler is None or (method.startswith("scene.") and not getattr(self, "retained", False)):
            raise LDSError(P.UNKNOWN_METHOD, "LDS has no method %s" % method)
        return await handler(params)

    # -- helpers ----------------------------------------------------------
    @staticmethod
    def surface(params):
        key = params.get("surface", "main")
        if not isinstance(key, str) or not key.isalnum() or len(key) > 32:
            raise ValueError("invalid surface")
        return key

    async def m_scene_install(self, params):
        key = self.surface(params)
        if key not in self.surfaces and len(self.surfaces) >= 32:
            raise LDSError(P.BACKPRESSURE, "surface capacity")
        scene = Scene(params["blob"], params.get("selected"))
        scene.previous = params.get("recover")
        if scene.previous:
            scene.sequence = 1
            scene.updated = float("-inf")
        self.surfaces[key] = scene
        if key not in self.visible:
            self.visible.append(key)
        self.focus = self.focus or key
        return dict(scene.status(), surface=key)

    async def m_scene_catalog(self, params):
        return dict(keys=list(self.surfaces), visible=self.visible, focus=self.focus)

    async def m_scene_sync(self, params):
        keys = params["keys"]
        visible = params["visible"]
        focus = params.get("focus")
        if (not isinstance(keys, list) or len(keys) > 32 or len(set(keys)) != len(keys)
                or not isinstance(visible, list) or len(set(visible)) != len(visible)
                or not set(visible) <= set(keys) or (focus and focus not in visible)):
            raise ValueError("invalid surface list")
        for key in keys:
            self.surface({"surface": key})
        self.surfaces = {k: self.surfaces[k] for k in keys if k in self.surfaces}
        self.visible = [k for k in visible if k in self.surfaces]
        self.focus = next((k for k in (focus, self.focus, *self.visible) if k in self.visible), None)
        for k, s in self.surfaces.items():
            if k != self.focus:
                s.pending = None
        return await self.m_scene_catalog({})

    async def m_scene_checkpoint(self, params):
        scene = self.surfaces.get(self.surface(params))
        if not scene:
            return {}
        result = scene.status()
        if params.get("scene") != scene.id:
            result["blob"] = scene.blob
        return result

    async def m_scene_poll(self, params):
        if not self.focus:
            return {"online": False, "reset": True}
        if params.get("cycle") and params.get("scene") == self.surfaces[self.focus].id:
            self.surfaces[self.focus].pending = None
            self.focus = self.visible[(self.visible.index(self.focus)+1) % len(self.visible)]
        key = params.get("surface")
        if key not in self.visible:
            key = self.focus
        if key == "desktop":
            self.surfaces[key].updated = self.surfaces[key].clock()
        return dict(self.surfaces[key].poll(params), surface=key,
                    visible=self.visible, focus=self.focus)

    async def m_scene_pulse(self, params):
        key = self.surface(params)
        scene = self.surfaces.get(key)
        if scene and scene.previous and params.get("scene") == scene.previous:
            scene.previous = None
        elif not scene or params.get("scene") != scene.id:
            return {"reset": True}
        return dict(scene.pulse(params), surface=key)

    async def m_scene_input(self, params):
        if not self.focus:
            raise LDSError(P.UNAVAILABLE, "no desktop scene")
        target = params.get("surface", self.focus)
        # Legacy clicks still focus on demand. Captured releases cannot steal focus.
        if params.get("requireFocus") is True and target != self.focus:
            return dict(self.surfaces[self.focus].status(), surface=self.focus,
                        accepted=False, reason="focus")
        if target not in self.visible:
            return dict(self.surfaces[self.focus].status(), surface=self.focus,
                        accepted=False, reason="stale")
        scene = self.surfaces[target]
        if target == "desktop":
            scene.updated = scene.clock()
        result = scene.input(params)
        if target == "desktop" and result.get("accepted") and scene.pending:
            result["desktopAction"] = scene.pending[1]
            scene.pending = None
        if result.get("accepted") and target != self.focus:
            self.surfaces[self.focus].pending = None
            self.focus = target
        self.counters["inputs"] += 1
        return dict(result, surface=target, visible=self.visible, focus=self.focus)

    def get_or_create_display(self, params, create=False):
        did = params.get("display")
        if did is None and create:
            did = "lds-" + uuid.uuid4().hex[:12]
        if not isinstance(did, str) or not DISPLAY_RE.fullmatch(did):
            raise LDSError(P.INVALID_REQUEST, "invalid display id")
        disp = self.displays.get(did)
        if disp is None and not create:
            raise LDSError(P.UNKNOWN_SERVICE, "unknown display %s" % did,
                           detail={"display": did})
        return did, disp

    def publish(self, topic, data):
        return self.client.publish(topic, data)

    # -- service methods --------------------------------------------------
    async def m_lds_info(self, params):
        return {"service": SERVICE_NAME, "version": SERVICE_VERSION,
                "protocol": P.PROTOCOL_VERSION, "displays": len(self.displays),
                "methods": METHODS,
                "rendering": "cell-grid composition and incremental glyph runs",
                "presentation": "GNU Emacs existing display backend (intermediate protocol boundary)"}

    async def m_lds_stats(self, params):
        return {"service": SERVICE_NAME, "uptime_s": round(
                    a.get_running_loop().time() - self.started, 3),
                "displays": len(self.displays),
                "surfaces": sum(len(d.surfaces) for d in self.displays.values()),
                "fonts": len(self.fonts), "images": len(self.images),
                "counters": dict(self.counters)}

    async def m_session_attach(self, params):
        did, existing = self.get_or_create_display(params, create=True)
        if existing is None:
            if len(self.displays) >= MAX_DISPLAYS:
                raise LDSError(P.SATURATED, "display limit reached",
                               retryable=True)
            width = _int(params.get("width", 640), "width", 16, 8192)
            height = _int(params.get("height", 384), "height", 16, 8192)
            cell_width = _int(params.get("cell_width", 8), "cell_width", 1, 128)
            cell_height = _int(params.get("cell_height", 16), "cell_height", 1, 128)
            cols = _int(params.get("cols", max(1, width // cell_width)),
                        "cols", 1, 1000)
            rows = _int(params.get("rows", max(1, height // cell_height)),
                        "rows", 1, 1000)
            if cols * rows > MAX_CELLS:
                raise LDSError(P.INVALID_REQUEST, "display grid too large")
            font = params.get("font", "default")
            if not isinstance(font, str) or not font:
                raise LDSError(P.INVALID_REQUEST, "invalid font")
            fg = _color(params.get("fg"), "#000000")
            bg = _color(params.get("bg"), "#dddddd")
            scale = params.get("scale", 1)
            if not isinstance(scale, (int, float)) or not 0.5 <= scale <= 4:
                raise LDSError(P.INVALID_REQUEST, "invalid scale")
            title = params.get("title", "LispM")
            if not isinstance(title, str) or len(title) > 256:
                raise LDSError(P.INVALID_REQUEST, "invalid title")
            disp = Display(did, width, height, cols, rows, cell_width,
                           cell_height, font, fg, bg, scale, title)
            self.displays[did] = disp
            resumed = False
            snapshot = None
        else:
            disp = existing
            if not disp.detached:
                self.counters["reconnects"] += 1
            disp.detached = False
            disp.epoch += 1
            resumed = True
            # Allow the bridge to re-present a changed frame geometry.
            width = params.get("width")
            height = params.get("height")
            if (type(width) is int and type(height) is int
                    and 16 <= width <= 8192 and 16 <= height <= 8192
                    and (width != disp.width or height != disp.height)):
                disp.root.resize(width, height)
                disp.width, disp.height = width, height
                disp.cols, disp.rows = disp.root.cols, disp.root.rows
                disp.composed = None
                disp.revision += 1
                disp.mark_damage({"x": 0, "y": 0, "width": width, "height": height})
            snapshot = disp.snapshot() if params.get("snapshot") else None
        async with disp.lock:
            self.counters["requests"] += 1
        await self.publish("lds.state", {
            "display": did, "state": "attached", "epoch": disp.epoch,
            "resumed": resumed, "revision": disp.revision})
        result = {"display": did, "epoch": disp.epoch, "resumed": resumed,
                  "revision": disp.revision, "cols": disp.cols,
                  "rows": disp.rows, "cell_width": disp.cell_width,
                  "cell_height": disp.cell_height}
        if snapshot is not None:
            result["snapshot"] = snapshot
        return result

    async def m_session_detach(self, params):
        did, disp = self.get_or_create_display(params)
        async with disp.lock:
            disp.detached = True
            epoch = disp.epoch
            revision = disp.revision
        await self.publish("lds.state", {"display": did, "state": "detached",
                                         "epoch": epoch, "revision": revision})
        return {"display": did, "detached": True, "epoch": epoch,
                "revision": revision}

    def _validate_geometry(self, params, disp):
        x = _int(params.get("x", 0), "x", -disp.width * 4, disp.width * 4)
        y = _int(params.get("y", 0), "y", -disp.height * 4, disp.height * 4)
        width = _int(params.get("width", disp.width), "width", 1, 8192)
        height = _int(params.get("height", disp.height), "height", 1, 8192)
        z = _int(params.get("z", 0), "z", -100000, 100000)
        return x, y, width, height, z

    async def m_surface_create(self, params):
        did, disp = self.get_or_create_display(params)
        sid = params.get("id")
        if not isinstance(sid, str) or not SURFACE_RE.fullmatch(sid):
            raise LDSError(P.INVALID_REQUEST, "invalid surface id")
        kind = params.get("kind", "window")
        if kind not in ("window", "frame", "menu", "alert", "panel", "panel-root"):
            raise LDSError(P.INVALID_REQUEST, "invalid surface kind")
        x, y, width, height, z = self._validate_geometry(params, disp)
        visible = bool(params.get("visible", True))
        title = params.get("title", "")
        if not isinstance(title, str) or len(title) > 256:
            raise LDSError(P.INVALID_REQUEST, "invalid title")
        parent = params.get("parent")
        if parent is not None:
            disp.surface(parent)
        async with disp.lock:
            if sid in disp.surfaces and not disp.surfaces[sid].destroyed:
                raise LDSError(P.CONFLICT, "surface already exists")
            live = [s for s in disp.surfaces.values() if not s.destroyed]
            if len(live) >= MAX_SURFACES:
                raise LDSError(P.SATURATED, "surface limit reached",
                               retryable=True)
            surface = Surface(disp, sid, kind, x, y, width, height, z,
                              visible, title, parent)
            if parent and parent!="root":
                surface.workspace=disp.surface(parent).workspace
            surface.check_cells()
            surface.revision = 1
            surface.damage_full()
            disp.surfaces[sid] = surface
            disp.revision += 1
            disp.mark_damage({"x": x, "y": y, "width": width, "height": height})
            result = {"display": did, "surface": sid, "revision": surface.revision,
                      "display_revision": disp.revision, "cols": surface.cols,
                      "rows": surface.rows}
        await self.publish("lds.state", {"display": did, "state": "surface-created",
                                         "surface": sid})
        return result

    async def m_surface_request(self, params):
        did, disp = self.get_or_create_display(params)
        async with disp.lock:
            s = disp.surface(params.get("surface"))
            if did not in ("frames-apps", "frames-viewer", "frames-primary", "frames-textedit") or s.id == "root":
                raise LDSError(P.INVALID_REQUEST, "not an adapter surface")
            action = params.get("action")
            if action not in ("move", "resize", "focus", "minimize", "restore"):
                raise LDSError(P.INVALID_REQUEST, "unknown frame action")
            if params.get("incarnation") != s.incarnation or params.get("revision") != s.revision:
                raise LDSError(P.STALE, "surface revision changed")
            now = a.get_running_loop().time()
            if getattr(s, "expires", 0) > now:
                raise LDSError(P.SATURATED, "frame busy")
            command = dict(id=s.id, action=action)
            if action == "move":
                command.update({k:_int(params.get(k), k, -32768, 32768) for k in ("x","y")})
            if action == "resize":
                command.update({k:_int(params.get(k), k, 32, 8192) for k in ("width","height")})
            s.intent_revision = s.revision
            s.intent = command
            s.expires = now + 1.5
            return {"accepted": True}

    async def m_surface_take(self, params):
        did, disp = self.get_or_create_display(params)
        async with disp.lock:
            now = a.get_running_loop().time()
            out = []
            for s in disp.surfaces.values():
                if getattr(s, "expires", 0) > now and s.intent_revision == s.revision:
                    out.append(dict(s.intent, ttl=s.expires-now))
                s.expires = 0
            return {"commands": out}

    async def m_surface_configure(self, params):
        did, disp = self.get_or_create_display(params)
        sid = params.get("surface")
        async with disp.lock:
            s = disp.surface(sid)
            if "incarnation" in params and params["incarnation"]!=s.incarnation:
                raise LDSError(P.STALE,"old window")
            if "minimized" in params and type(params["minimized"])!=bool:
                raise LDSError(P.INVALID_REQUEST,"invalid minimized state")
            changed = False
            if "x" in params:
                s.x = _int(params["x"], "x", -disp.width * 4, disp.width * 4)
                changed = True
            if "y" in params:
                s.y = _int(params["y"], "y", -disp.height * 4, disp.height * 4)
                changed = True
            if "width" in params or "height" in params:
                w = _int(params.get("width", s.width), "width", 1, 8192)
                h = _int(params.get("height", s.height), "height", 1, 8192)
                if w != s.width or h != s.height:
                    s.resize(w, h)
                    changed = True
            if "z" in params:
                s.z = _int(params["z"], "z", -100000, 100000)
                changed = True
            if "shaded" in params:
                if type(params["shaded"])!=bool or sid=="root":
                    raise LDSError(P.INVALID_REQUEST,"invalid shade state")
                s.shaded=params["shaded"]
                changed=True
            if "minimized" in params:
                s.minimized=params["minimized"]
                if s.minimized and disp.focused==sid: disp.focused=None
                changed=True
            if "visible" in params:
                s.visible = bool(params["visible"])
                if not s.visible and disp.focused == sid:
                    disp.focused = None
                changed = True
            if "title" in params:
                if not isinstance(params["title"], str) or len(params["title"]) > 256:
                    raise LDSError(P.INVALID_REQUEST, "invalid title")
                s.title = params["title"]
                changed = True
            if changed:
                s.revision += 1
                s.damage_full()
                disp.revision += 1
                disp.mark_damage({"x": max(0, s.x), "y": max(0, s.y),
                                    "width": s.width, "height": s.height})
            result = {"display": did, "surface": sid, "revision": s.revision,
                      "display_revision": disp.revision}
        return result

    async def m_surface_destroy(self, params):
        did, disp = self.get_or_create_display(params)
        sid = params.get("surface")
        if sid == "root":
            raise LDSError(P.INVALID_REQUEST, "the root surface cannot be destroyed")
        async with disp.lock:
            s = disp.surface(sid)
            if any(ch.parent==sid for ch in disp.surfaces.values()):
                raise LDSError(P.CONFLICT,"destroy child surfaces first")
            disp.saved_focus={k:v for k,v in disp.saved_focus.items() if v!=sid}
            if "incarnation" in params and params["incarnation"]!=s.incarnation:
                raise LDSError(P.STALE,"old window")
            if (did=="frames-apps" and params.get("releaseScene") is True
                    and params.get("incarnation")==s.incarnation and sid.startswith("sdk")
                    and getattr(self,"retained",False)):
                self.surfaces.pop(sid,None)
                if sid in self.visible: self.visible.remove(sid)
                if self.focus==sid: self.focus=next(iter(self.visible),None)
            del disp.surfaces[sid]
            s.destroyed = True
            s.visible = False
            s.damage = []
            disp.revision += 1
            disp.mark_damage({"x": max(0, s.x), "y": max(0, s.y),
                                "width": s.width, "height": s.height})
            if disp.focused == sid:
                disp.focused = None
            result = {"display": did, "surface": sid, "destroyed": True,
                      "display_revision": disp.revision}
        await self.publish("lds.state", {"display": did, "state": "surface-destroyed",
                                         "surface": sid})
        return result

    async def m_surface_list(self, params):
        did, disp = self.get_or_create_display(params)
        async with disp.lock:
            rows = []
            for s in sorted(disp.surfaces.values(), key=lambda s: (s.z, s.order)):
                if s.destroyed:
                    continue
                rows.append({"id": s.id, "incarnation": s.incarnation, "kind": s.kind, "x": s.x, "y": s.y,
                             "width": s.width, "height": s.height, "z": s.z,
                             "mapped":s.visible, "visible": s.shown, "shaded":s.shaded, "minimized":s.minimized, "activeSpace":s.workspace==disp.workspace, "workspace":s.workspace, "parent":s.parent, "title": s.title,
                             "revision": s.revision, "focused": disp.focused == s.id})
        return {"display": did, "surfaces": rows, "focused": disp.focused,
                "revision": disp.revision}

    async def m_frame_present(self, params):
        did, disp = self.get_or_create_display(params)
        sid = params.get("id", "frame")
        if not isinstance(sid, str) or not SURFACE_RE.fullmatch(sid):
            raise LDSError(P.INVALID_REQUEST, "invalid frame id")
        x, y, width, height, z = self._validate_geometry(params, disp)
        title = params.get("title", disp.title)
        if not isinstance(title, str) or len(title) > 256:
            raise LDSError(P.INVALID_REQUEST, "invalid title")
        visible = bool(params.get("visible", True))
        focused = bool(params.get("focused", False))
        async with disp.lock:
            s = disp.surfaces.get(sid)
            created = s is None or s.destroyed
            if created:
                live = [s2 for s2 in disp.surfaces.values() if not s2.destroyed]
                if len(live) >= MAX_SURFACES:
                    raise LDSError(P.SATURATED, "surface limit reached",
                                   retryable=True)
                s = Surface(disp, sid, "frame", x, y, width, height, z,
                            visible, title)
                s.check_cells()
                disp.surfaces[sid] = s
                s.revision = 1
            else:
                s.kind = "frame"
                if (s.width, s.height) != (width, height):
                    s.resize(width, height)
                s.x, s.y, s.z = x, y, z
                s.visible, s.title = visible, title
            if focused:
                disp.focused = sid
            s.damage_full()
            s.revision += 1
            disp.revision += 1
            disp.mark_damage({"x": max(0, x), "y": max(0, y),
                                "width": width, "height": height})
            result = {"display": did, "frame": sid, "surface": sid,
                      "created": created, "focused": disp.focused,
                      "revision": s.revision, "display_revision": disp.revision}
        await self.publish("lds.frame.presented", {
            "display": did, "frame": sid, "title": title, "x": x, "y": y,
            "width": width, "height": height, "visible": visible,
            "focused": focused})
        return result

    def _glyph(self, disp, src, defaults=None):
        if not isinstance(src, dict):
            raise LDSError(P.INVALID_REQUEST, "glyph must be an object")
        ch = src.get("ch", " ")
        if not isinstance(ch, str) or len(ch) != 1:
            raise LDSError(P.INVALID_REQUEST, "glyph ch must be one character")
        defaults = defaults or {}
        face = src.get("face", defaults.get("face", "default"))
        font = src.get("font", defaults.get("font", disp.font))
        if not isinstance(face, str) or not isinstance(font, str):
            raise LDSError(P.INVALID_REQUEST, "glyph face and font must be strings")
        fg = _color(src.get("fg", defaults.get("fg")), disp.fg)
        bg = _color(src.get("bg", defaults.get("bg")), disp.bg)
        glyph = {"ch": ch, "face": face, "font": font, "fg": fg, "bg": bg}
        if "image" in src:
            if not isinstance(src["image"], str):
                raise LDSError(P.INVALID_REQUEST, "image reference must be a string")
            glyph["image"] = src["image"]
        return glyph

    def _draw_text(self, disp, s, x, y, text, attrs):
        if not isinstance(text, str) or len(text) > MAX_TEXT:
            raise LDSError(P.INVALID_REQUEST, "text too long")
        cx, cy = x, y
        minx = miny = 10 ** 9
        maxx = maxy = -1
        for ch in text:
            if ch == "\n":
                cx, cy = x, cy + 1
                continue
            if ch == "\r":
                cx = x
                continue
            if 0 <= cy < s.rows and 0 <= cx < s.cols:
                glyph = dict(attrs)
                glyph["ch"] = ch
                s.grid[cy][cx] = glyph
                minx, miny = min(minx, cx), min(miny, cy)
                maxx, maxy = max(maxx, cx), max(maxy, cy)
            cx += 1
        if maxx >= minx:
            s.add_damage(minx, miny, maxx - minx + 1, maxy - miny + 1)

    def _apply_ops(self, disp, s, ops):
        if not isinstance(ops, list) or len(ops) > MAX_OPS_PER_UPDATE:
            raise LDSError(P.INVALID_REQUEST, "ops must be a bounded list")
        # Validate first, then apply, so a bad op never leaves a partial update.
        prepared = []
        for op in ops:
            if not isinstance(op, dict):
                raise LDSError(P.INVALID_REQUEST, "op must be an object")
            kind = op.get("op")
            if kind == "text":
                x = _int(op.get("x"), "x", 0, s.cols)
                y = _int(op.get("y"), "y", 0, s.rows)
                text = op.get("text")
                if not isinstance(text, str) or len(text) > MAX_TEXT:
                    raise LDSError(P.INVALID_REQUEST, "invalid text")
                attrs = {"face": op.get("face", "default"),
                         "font": op.get("font", disp.font),
                         "fg": _color(op.get("fg"), disp.fg),
                         "bg": _color(op.get("bg"), disp.bg)}
                prepared.append((kind, x, y, text, attrs))
            elif kind == "glyphs":
                x = _int(op.get("x"), "x", 0, s.cols)
                y = _int(op.get("y"), "y", 0, s.rows)
                glyphs = op.get("glyphs")
                if not isinstance(glyphs, list) or len(glyphs) > MAX_GLYPHS:
                    raise LDSError(P.INVALID_REQUEST, "invalid glyph list")
                defaults = {"face": op.get("face", "default"),
                            "font": op.get("font", disp.font),
                            "fg": op.get("fg"), "bg": op.get("bg")}
                prepared.append((kind, x, y,
                                 [self._glyph(disp, g, defaults) for g in glyphs]))
            elif kind in ("clear", "fill"):
                x = _int(op.get("x", 0), "x", 0, s.cols)
                y = _int(op.get("y", 0), "y", 0, s.rows)
                w = _int(op.get("w", op.get("width", s.cols - x)), "w", 0, s.cols)
                h = _int(op.get("h", op.get("height", s.rows - y)), "h", 0, s.rows)
                bg = _color(op.get("bg"), disp.bg)
                ch = op.get("ch", " ") if kind == "fill" else " "
                if not isinstance(ch, str) or len(ch) != 1:
                    raise LDSError(P.INVALID_REQUEST, "fill ch must be one character")
                glyph = {"ch": ch, "face": op.get("face", "default"),
                         "font": op.get("font", disp.font),
                         "fg": _color(op.get("fg"), disp.fg), "bg": bg}
                prepared.append((kind, x, y, w, h, glyph))
            elif kind == "image":
                x = _int(op.get("x"), "x", 0, s.cols)
                y = _int(op.get("y"), "y", 0, s.rows)
                w = _int(op.get("w"), "w", 1, s.cols)
                h = _int(op.get("h"), "h", 1, s.rows)
                resource = op.get("resource")
                if not isinstance(resource, str) or not resource:
                    raise LDSError(P.INVALID_REQUEST, "image needs a resource")
                alt = op.get("alt", "#")
                if not isinstance(alt, str) or len(alt) != 1:
                    raise LDSError(P.INVALID_REQUEST, "image alt must be one character")
                prepared.append((kind, x, y, w, h, resource, alt))
            elif kind == "damage":
                rects = op.get("rects")
                if not isinstance(rects, list) or len(rects) > MAX_DAMAGE_RECTS:
                    raise LDSError(P.INVALID_REQUEST, "invalid damage rects")
                clean = []
                for r in rects:
                    if not isinstance(r, dict):
                        raise LDSError(P.INVALID_REQUEST, "damage rect must be an object")
                    clean.append((_int(r.get("x", 0), "x", 0, s.cols),
                                  _int(r.get("y", 0), "y", 0, s.rows),
                                  _int(r.get("w", r.get("width", 0)), "w", 0, s.cols),
                                  _int(r.get("h", r.get("height", 0)), "h", 0, s.rows)))
                prepared.append((kind, clean))
            else:
                raise LDSError(P.INVALID_REQUEST, "unknown display op %r" % kind)
        for item in prepared:
            kind = item[0]
            if kind == "text":
                _, x, y, text, attrs = item
                self._draw_text(disp, s, x, y, text, attrs)
            elif kind == "glyphs":
                _, x, y, glyphs = item
                cx, cy = x, y
                for g in glyphs:
                    if 0 <= cy < s.rows and 0 <= cx < s.cols:
                        s.grid[cy][cx] = dict(g)
                    cx += 1
                if glyphs:
                    w = min(len(glyphs), max(0, s.cols - x))
                    if w > 0 and y < s.rows:
                        s.add_damage(x, y, w, 1)
            elif kind in ("clear", "fill"):
                _, x, y, w, h, glyph = item
                for row in range(y, min(s.rows, y + h)):
                    for col in range(x, min(s.cols, x + w)):
                        s.grid[row][col] = dict(glyph)
                s.add_damage(x, y, w, h)
            elif kind == "image":
                _, x, y, w, h, resource, alt = item
                for row in range(y, min(s.rows, y + h)):
                    for col in range(x, min(s.cols, x + w)):
                        s.grid[row][col] = {
                            "ch": alt, "face": "default", "font": disp.font,
                            "fg": disp.fg, "bg": disp.bg, "image": resource}
                s.add_damage(x, y, w, h)
            elif kind == "damage":
                for (x, y, w, h) in item[1]:
                    s.add_damage(x, y, w, h)

    async def m_display_update(self, params):
        did, disp = self.get_or_create_display(params)
        sid = params.get("surface")
        revision = params.get("revision", params.get("base_revision"))
        if type(revision) is not int or revision < 0:
            raise LDSError(P.INVALID_REQUEST, "base revision must be a non-negative integer")
        epoch = params.get("epoch")
        if epoch is not None and (type(epoch) is not int or epoch != disp.epoch):
            raise LDSError(P.STALE, "display epoch is stale", retryable=True,
                           detail={"epoch": disp.epoch,
                                   "snapshot_required": True})
        ops = params.get("ops", [])
        async with disp.lock:
            s = disp.surface(sid)
            if revision != s.revision:
                raise LDSError(P.STALE, "surface revision is stale", retryable=True,
                               detail={"surface": s.id,
                                       "revision": s.revision,
                                       "display_revision": disp.revision,
                                       "snapshot_required": True})
            self._apply_ops(disp, s, ops)
            s.revision += 1
            disp.revision += 1
            self.counters["updates"] += 1
            result = {"display": did, "surface": s.id, "revision": s.revision,
                      "display_revision": disp.revision}
        return result

    def _compose(self, disp):
        grid = [[disp.blank() for _ in range(disp.cols)] for _ in range(disp.rows)]
        for s in sorted(disp.surfaces.values(), key=lambda s: (s.z, s.order)):
            if s.destroyed or not s.shown:
                continue
            ox = round(s.x / disp.cell_width)
            oy = round(s.y / disp.cell_height)
            for row in range(s.rows):
                dy = oy + row
                if not 0 <= dy < disp.rows:
                    continue
                srcrow = s.grid[row]
                dstrow = grid[dy]
                for col in range(s.cols):
                    dx = ox + col
                    if not 0 <= dx < disp.cols:
                        continue
                    cell = dict(srcrow[col])
                    cell["surface"] = s.id
                    dstrow[dx] = cell
        return grid

    def _diff_grid(self, old, new):
        runs = []
        rows = len(new)
        cols = len(new[0]) if rows else 0
        old = old if old is not None else [[None] * cols for _ in range(rows)]
        for y in range(rows):
            x = 0
            while x < cols:
                if old[y][x] == new[y][x]:
                    x += 1
                    continue
                start = x
                glyphs = []
                while x < cols and old[y][x] != new[y][x]:
                    glyphs.append(new[y][x])
                    x += 1
                runs.append({"x": start, "y": y, "width": x - start,
                             "height": 1, "glyphs": glyphs})
        return runs

    async def m_display_redisplay(self, params):
        did, disp = self.get_or_create_display(params)
        async with disp.lock:
            new = self._compose(disp)
            runs = self._diff_grid(disp.composed, new)
            disp.composed = new
            damage = disp.damage or []
            surfaces = []
            seen = set()
            for r in runs:
                for g in r["glyphs"]:
                    s = g.get("surface")
                    if s and s not in seen:
                        seen.add(s)
                        surfaces.append(s)
            frame = {"display": did, "revision": disp.revision,
                     "epoch": disp.epoch, "seq": disp.event_seq,
                     "damage": damage,
                     "updates": runs,
                     "surfaces": surfaces,
                     "full": not runs and bool(damage),
                     "cols": disp.cols, "rows": disp.rows,
                     "text": ["".join(c.get("ch", " ") for c in row)
                              for row in new]}
            disp.event_seq += 1
            disp.damage = []
            for s in disp.surfaces.values():
                s.damage = []
            disp.last_frame = frame
            self.counters["frames"] += 1
        await self.publish("lds.frame", frame)
        return {"display": did, "revision": disp.revision, "seq": frame["seq"],
                "updates": len(runs), "damage": damage, "epoch": disp.epoch}

    async def m_display_invalidate(self, params):
        did, disp = self.get_or_create_display(params)
        rects = params.get("rects")
        async with disp.lock:
            if rects is None:
                disp.damage = disp.full_damage_rects()
                for s in disp.surfaces.values():
                    if not s.destroyed:
                        s.damage_full()
            else:
                if not isinstance(rects, list) or len(rects) > MAX_DAMAGE_RECTS:
                    raise LDSError(P.INVALID_REQUEST, "invalid rects")
                clean = []
                for r in rects:
                    if not isinstance(r, dict):
                        raise LDSError(P.INVALID_REQUEST, "rect must be an object")
                    clean.append({
                        "x": _int(r.get("x", 0), "x", 0, disp.width),
                        "y": _int(r.get("y", 0), "y", 0, disp.height),
                        "width": _int(r.get("width", r.get("w", 0)), "width", 0, disp.width),
                        "height": _int(r.get("height", r.get("h", 0)), "height", 0, disp.height)})
                for rect in clean:
                    disp.mark_damage(rect)
                # Mark intersecting surfaces damaged.
                for s in disp.surfaces.values():
                    if s.destroyed:
                        continue
                    for r in clean:
                        ix0 = max(s.x, r["x"])
                        iy0 = max(s.y, r["y"])
                        ix1 = min(s.x + s.width, r["x"] + r["width"])
                        iy1 = min(s.y + s.height, r["y"] + r["height"])
                        if ix1 > ix0 and iy1 > iy0:
                            s.add_damage((ix0 - s.x) // disp.cell_width,
                                         (iy0 - s.y) // disp.cell_height,
                                         max(1, (ix1 - ix0 + disp.cell_width - 1) // disp.cell_width),
                                         max(1, (iy1 - iy0 + disp.cell_height - 1) // disp.cell_height))
                            s.revision += 1
            disp.revision += 1
            result = {"display": did, "revision": disp.revision,
                      "damage": disp.damage, "epoch": disp.epoch}
        await self.publish("lds.invalidate", {"display": did, "revision": disp.revision,
                                              "damage": result["damage"]})
        return result

    async def m_display_workspace(self,params):
        """Switch or relocate an entire window family without destroying it."""
        did,disp=self.get_or_create_display(params)
        dest=_int(params["workspace"],"workspace",1,2**53-1)
        action=params.get("action","switch")
        async with disp.lock:
            if action=="switch":
                live=params.get("live")
                if live is not None:
                    if (not isinstance(live,list) or not 1<=len(live)<=8 or dest not in live
                            or any(type(k)!=int or not 0<k<2**53 for k in live)):
                        raise LDSError(P.INVALID_REQUEST,"invalid workspace catalog")
                    for item in disp.surfaces.values():
                        if item.id!="root" and item.workspace not in live:
                            item.workspace=dest
                            item.revision+=1
                    disp.saved_focus={k:v for k,v in disp.saved_focus.items() if k in live}
                if dest!=disp.workspace:
                    if disp.focused and (live is None or disp.workspace in live):
                        if len(disp.saved_focus)>=MAX_SURFACES:
                            disp.saved_focus.pop(next(iter(disp.saved_focus)))
                        disp.saved_focus[disp.workspace]=disp.focused
                    disp.workspace=dest
                    focused=disp.surfaces.get(disp.saved_focus.pop(dest,None))
                    disp.focused=focused.id if focused and focused.shown else None
            elif action=="move":
                top=disp.surface(params["surface"])
                if top.id=="root" or top.parent not in (None,"root"):
                    raise LDSError(P.INVALID_REQUEST,"move top-level window only")
                if params.get("incarnation")!=top.incarnation or params.get("revision")!=top.revision:
                    raise LDSError(P.STALE,"stale window")
                family={top.id}
                while True:
                    more={s.id for s in disp.surfaces.values() if s.parent in family}-family
                    if not more: break
                    family.update(more)
                for key in family:
                    s=disp.surfaces[key]
                    s.workspace=dest
                    s.revision+=1
                disp.saved_focus={k:v for k,v in disp.saved_focus.items() if v not in family}
                if disp.focused in family and dest!=disp.workspace: disp.focused=None
            else: raise LDSError(P.INVALID_REQUEST,"invalid workspace action")
            disp.revision+=1
            disp.damage=disp.full_damage_rects()
            result=dict(display=did,workspace=disp.workspace,focused=disp.focused,revision=disp.revision)
        await self.publish("lds.state",dict(result,state="workspace"))
        return result

    async def m_display_snapshot(self, params):
        did, disp = self.get_or_create_display(params)
        async with disp.lock:
            snap = disp.snapshot()
        return snap

    async def m_display_sync(self, params):
        did, disp = self.get_or_create_display(params)
        revision = _int(params.get("revision", -1), "revision", -1, 2 ** 31)
        async with disp.lock:
            if revision == disp.revision:
                return {"display": did, "revision": disp.revision,
                        "up_to_date": True, "epoch": disp.epoch}
            snap = disp.snapshot()
        return {"display": did, "revision": disp.revision,
                "up_to_date": False, "epoch": disp.epoch, "snapshot": snap}

    async def m_display_restore(self, params):
        did, existing = self.get_or_create_display(params, create=True)
        snap = params.get("snapshot")
        if not isinstance(snap, dict):
            raise LDSError(P.INVALID_REQUEST, "restore requires a snapshot")
        surfaces = snap.get("surfaces")
        if not isinstance(surfaces, list) or len(surfaces) > MAX_SURFACES:
            raise LDSError(P.INVALID_REQUEST, "invalid snapshot surfaces")
        width = _int(snap.get("width", 640), "width", 16, 8192)
        height = _int(snap.get("height", 384), "height", 16, 8192)
        cell_width = _int(snap.get("cell_width", 8), "cell_width", 1, 128)
        cell_height = _int(snap.get("cell_height", 16), "cell_height", 1, 128)
        cols = _int(snap.get("cols", max(1, width // cell_width)), "cols", 1, 1000)
        rows = _int(snap.get("rows", max(1, height // cell_height)), "rows", 1, 1000)
        if cols * rows > MAX_CELLS:
            raise LDSError(P.INVALID_REQUEST, "snapshot grid too large")
        font = snap.get("font", "default")
        fg = _color(snap.get("fg"), "#000000")
        bg = _color(snap.get("bg"), "#dddddd")
        scale = snap.get("scale", 1)
        if not isinstance(scale, (int, float)) or not 0.5 <= scale <= 4:
            raise LDSError(P.INVALID_REQUEST, "invalid scale")
        title = snap.get("title", "LispM")
        if not isinstance(title, str) or len(title) > 256:
            raise LDSError(P.INVALID_REQUEST, "invalid title")
        if existing is None and len(self.displays)>=MAX_DISPLAYS:
            raise LDSError(P.SATURATED,"display limit")
        # Construct separately. A bad final row must leave the live display intact.
        disp=Display(did,width,height,cols,rows,cell_width,cell_height,font,fg,bg,scale,title)
        disp.workspace=_int(snap.get("workspace",1),"workspace",1,2**53-1)
        async with (existing.lock if existing else disp.lock):
            if existing:
                disp.epoch=existing.epoch+int(bool(params.get("new_epoch",True)))
            seen=set()
            focus = snap.get("focused")
            for row in surfaces:
                if not isinstance(row, dict):
                    raise LDSError(P.INVALID_REQUEST, "invalid surface record")
                sid = row.get("id")
                if not isinstance(sid, str) or not SURFACE_RE.fullmatch(sid):
                    raise LDSError(P.INVALID_REQUEST, "invalid surface id")
                s = Surface(disp, sid, row.get("kind", "window"),
                            _int(row.get("x", 0), "x", -disp.width * 4, disp.width * 4),
                            _int(row.get("y", 0), "y", -disp.height * 4, disp.height * 4),
                            _int(row.get("width", disp.width), "width", 1, 8192),
                            _int(row.get("height", disp.height), "height", 1, 8192),
                            _int(row.get("z", 0), "z", -100000, 100000),
                            bool(row.get("visible", True)),
                            row.get("title", ""), row.get("parent"))
                s.shaded=bool(row.get("shaded",False)) and sid!="root"
                s.minimized=bool(row.get("minimized",False)) and sid!="root"
                if sid in seen: raise LDSError(P.INVALID_REQUEST,"duplicate surface")
                seen.add(sid)
                if sid!="root":
                    s.workspace=_int(row.get("workspace",disp.workspace),"workspace",1,2**53-1)
                elif s.parent is not None: raise LDSError(P.INVALID_REQUEST,"root has parent")
                s.check_cells()
                grid = row.get("grid")
                if isinstance(grid, list) and len(grid) == s.rows:
                    for gy in range(s.rows):
                        src = grid[gy] if isinstance(grid[gy], list) else []
                        for gx in range(min(s.cols, len(src))):
                            cell = src[gx]
                            if isinstance(cell, dict) and isinstance(cell.get("ch"), str):
                                s.grid[gy][gx] = {
                                    "ch": cell.get("ch", " ")[:1] or " ",
                                    "face": str(cell.get("face", "default")),
                                    "font": str(cell.get("font", disp.font)),
                                    "fg": _color(cell.get("fg"), disp.fg),
                                    "bg": _color(cell.get("bg"), disp.bg)}
                                if "image" in cell and isinstance(cell["image"], str):
                                    s.grid[gy][gx]["image"] = cell["image"]
                s.revision = _int(row.get("revision", 1), "revision", 1, 2 ** 31)
                s.damage_full()
                disp.surfaces[sid] = s
            if "root" not in disp.surfaces:
                disp.surfaces["root"] = disp.root
            disp.root=disp.surfaces["root"]
            for child in disp.surfaces.values():
                chain=set()
                node=child
                while node.parent is not None:
                    if node.id in chain: raise LDSError(P.INVALID_REQUEST,"parent cycle")
                    chain.add(node.id)
                    node=disp.surface(node.parent)
                    if node.id!="root" and node.workspace!=child.workspace:
                        raise LDSError(P.INVALID_REQUEST,"split family")
            history=snap.get("savedFocus",[])
            if not isinstance(history,list) or len(history)>MAX_SURFACES:
                raise LDSError(P.INVALID_REQUEST,"invalid focus history")
            for key,sid in history:
                key=_int(key,"workspace",1,2**53-1)
                if disp.surface(sid).workspace==key: disp.saved_focus[key]=sid
            disp.focused = focus if focus in disp.surfaces and disp.surfaces[focus].shown else None
            disp.revision = _int(snap.get("revision", disp.revision), "revision",
                                 0, 2 ** 31)
            disp.damage = disp.full_damage_rects()
            self.displays[did]=disp
            self.counters["restores"] += 1
            snapshot = disp.snapshot()
        await self.publish("lds.state", {"display": did, "state": "restored",
                                         "epoch": disp.epoch,
                                         "revision": disp.revision})
        return {"display": did, "epoch": disp.epoch, "revision": disp.revision,
                "surfaces": len(snapshot["surfaces"]), "snapshot": snapshot}

    async def m_input_dispatch(self, params):
        did, disp = self.get_or_create_display(params)
        event = params.get("event")
        if not isinstance(event, dict):
            raise LDSError(P.INVALID_REQUEST, "event must be an object")
        kind = event.get("kind", "key")
        if kind not in ("key", "mouse", "text", "command", "focus"):
            raise LDSError(P.INVALID_REQUEST, "invalid input event kind")
        epoch = params.get("epoch")
        async with disp.lock:
            if epoch is not None and type(epoch) is int and epoch != disp.epoch:
                raise LDSError(P.STALE, "display epoch is stale", retryable=True,
                               detail={"epoch": disp.epoch})
            target = None
            if "nativeWindow" in event:
                target=disp.surface(event["nativeWindow"])
                if (not target.shown or target.incarnation!=event.get("incarnation")
                        or target.id=="root" or did!="frames-apps"):
                    raise LDSError(P.STALE,"unavailable window")
                if event.get("phase") in ("focus","down"):
                    for i,item in enumerate(sorted((s for s in disp.surfaces.values()
                            if s.workspace==disp.workspace and s!=target),key=lambda s:(s.z,s.order))):
                        item.z=i
                    target.z=len(disp.surfaces)
                    disp.focused=target.id
                    disp.revision+=1
                    disp.damage=disp.full_damage_rects()
                elif event.get("phase") not in ("cancel","close") and disp.focused!=target.id:
                    raise LDSError(P.STALE,"unfocused window")
                if event.get("phase")=="cancel" and disp.focused==target.id:
                    disp.focused=None
                    disp.revision+=1
            elif kind == "mouse":
                x = _int(event.get("x"), "x", -10 ** 6, 10 ** 6)
                y = _int(event.get("y"), "y", -10 ** 6, 10 ** 6)
                for s in sorted(disp.surfaces.values(), key=lambda s: (s.z, s.order),
                                reverse=True):
                    if s.destroyed or not s.shown or s.id == "root":
                        continue
                    if s.x <= x < s.x + s.width and s.y <= y < s.y + s.height:
                        target = s
                        break
                if target is None:
                    target = disp.root
            elif kind == "focus":
                sid = event.get("surface")
                target = disp.surface(sid) if sid is not None else disp.root
                if not target.shown:
                    raise LDSError(P.INVALID_REQUEST, "hidden surface")
                if sid and did in ("frames-viewer", "frames-apps", "frames-primary", "frames-textedit"):
                    # Validate all affected locks before changing any state.
                    peers = [p for name, p in self.displays.items()
                             if name != did and name in ("frames-viewer", "frames-apps", "frames-primary", "frames-textedit") and p.focused]
                    if any(p.lock.locked() for p in peers):
                        raise LDSError(P.SATURATED, "focus transfer busy")
                    for peer in peers:
                        peer.focused = None
                        peer.revision += 1
                disp.focused = sid
                disp.revision += 1
            else:
                if disp.focused and disp.focused in disp.surfaces and disp.surfaces[disp.focused].shown:
                    target = disp.surfaces[disp.focused]
                else:
                    target = disp.root
            disp.input_seq += 1
            routed = {"display": did, "sequence": disp.input_seq,
                      "epoch": disp.epoch, "kind": kind,
                      "target": target.id, "frame": target.id if target.kind == "frame" else None,
                      "focused": disp.focused, "event": dict(event)}
            self.counters["inputs"] += 1
        await self.publish("lds.input", routed)
        return {"routed": True, "display": did, "sequence": disp.input_seq,
                "target": routed["target"], "frame": routed["frame"],
                "epoch": disp.epoch}

    async def m_font_register(self, params):
        name = params.get("name")
        if not isinstance(name, str) or not name or len(name) > 96:
            raise LDSError(P.INVALID_REQUEST, "invalid font name")
        family = params.get("family", name)
        size = params.get("size", 12)
        weight = params.get("weight", "regular")
        slant = params.get("slant", "roman")
        attrs = params.get("attributes", {})
        if not isinstance(family, str) or not isinstance(attrs, dict):
            raise LDSError(P.INVALID_REQUEST, "invalid font attributes")
        if type(size) not in (int, float) or not 1 <= size <= 512:
            raise LDSError(P.INVALID_REQUEST, "invalid font size")
        entry = {"name": name, "family": family, "size": size,
                 "weight": str(weight), "slant": str(slant),
                 "attributes": attrs}
        self.fonts[name] = entry
        return {"font": entry, "fonts": len(self.fonts)}

    async def m_font_list(self, params):
        return {"fonts": list(self.fonts.values())}

    async def m_image_register(self, params):
        iid = params.get("id")
        if not isinstance(iid, str) or not iid or len(iid) > 128:
            raise LDSError(P.INVALID_REQUEST, "invalid image id")
        width = _int(params.get("width", 1), "width", 1, 8192)
        height = _int(params.get("height", 1), "height", 1, 8192)
        fmt = params.get("format", "rgba")
        if not isinstance(fmt, str) or len(fmt) > 32:
            raise LDSError(P.INVALID_REQUEST, "invalid image format")
        data = params.get("data")
        if data is not None and (not isinstance(data, str) or len(data) > MAX_RESOURCE_BYTES):
            raise LDSError(P.INVALID_REQUEST, "image data must be bounded text")
        entry = {"id": iid, "width": width, "height": height, "format": fmt,
                 "sha": params.get("sha256") if isinstance(params.get("sha256"), str) else None,
                 "has_data": data is not None}
        self.images[iid] = entry
        return {"image": entry, "images": len(self.images)}

    async def m_image_list(self, params):
        return {"images": list(self.images.values())}


async def _main(argv):
    parser = argparse.ArgumentParser(description="LispM Display System service")
    parser.add_argument("--broker", required=True, help="Unified IPC broker socket")
    parser.add_argument("--client", default=SERVICE_NAME, help="service client id")
    parser.add_argument("--retained", action="store_true")
    args = parser.parse_args(argv)
    service = DisplayService(args.broker, args.client)
    service.retained = args.retained
    await service.run()


if __name__ == "__main__":
    a.run(_main(sys.argv[1:]))
