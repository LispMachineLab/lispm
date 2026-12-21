# SPDX-License-Identifier: AGPL-3.0-or-later
"""Retained desktop SVG. Only Lisp supplies artwork, hit boxes and transitions."""
import base64
import json
import time
import uuid
import zlib

MAX_BYTES = 2 * 1024 * 1024
MAX_PACKED = 112000


def pack(value):
    raw = json.dumps(value, ensure_ascii=False, separators=(",", ":")).encode()
    if len(raw) > MAX_BYTES:
        raise ValueError("scene too large")
    data = base64.b64encode(zlib.compress(raw, 3)).decode()
    if len(data) > MAX_PACKED:
        raise ValueError("compressed scene too large")
    return data


def unpack(data):
    if not isinstance(data, str) or len(data) > MAX_PACKED:
        raise ValueError("bad scene envelope")
    decoder = zlib.decompressobj()
    try:
        raw = decoder.decompress(base64.b64decode(data, validate=True), MAX_BYTES + 1)
    except zlib.error as err:
        raise ValueError("bad compression") from err
    if not decoder.eof or decoder.unused_data or len(raw) > MAX_BYTES:
        raise ValueError("incomplete or oversized scene")
    return json.loads(raw.decode())


class Scene:
    def __init__(self, blob, selected=None, clock=time.monotonic):
        data = unpack(blob)
        self.blob = blob
        self.clock = clock
        self.id = uuid.uuid4().hex
        self.width, self.height = data["width"], data["height"]
        if any(type(n) is not int or not 1 <= n <= 8192 for n in (self.width, self.height)):
            raise ValueError("invalid viewport")
        self.prefix, self.suffix = data["prefix"], data["suffix"]
        self.base = data.get("base")
        if self.base is not None and (not isinstance(self.base, str) or not self.base.startswith("/")):
            raise ValueError("invalid wallpaper path")
        self.icons = data["icons"]
        if not isinstance(self.icons, list) or len(self.icons) > 128:
            raise ValueError("invalid icon count")
        keys = [None]
        for key, rect, normal, active in self.icons:
            if (not isinstance(key, str) or not key or key in keys or
                    len(rect) != 4 or any(type(x) is not int for x in rect) or
                    not isinstance(normal, str) or not isinstance(active, str)):
                raise ValueError("invalid layer")
            keys.append(key)
        self.steps = dict(zip(keys, data["steps"]))
        if (len(self.steps) != len(keys) or selected not in keys or
                any(len(pair) not in (2, 4) or any(k not in keys for k in pair)
                    for pair in self.steps.values())):
            raise ValueError("invalid navigation")
        self.selected = selected
        self.updated = clock()
        self.sequence = 0
        self.revision = 1
        self.pending = None
        self.rendered = self.render(selected)

    def render(self, selected):
        parts = [active if k == selected else normal for k, _, normal, active in self.icons]
        return pack(self.prefix + "".join(parts) + self.suffix)

    def status(self):
        return dict(scene=self.id, revision=self.revision, selected=self.selected,
                    sequence=self.sequence, online=self.clock() - self.updated < 1.5)

    def poll(self, params):
        result = self.status()
        if params.get("scene") != self.id or params.get("revision") != self.revision:
            result.update(svg=self.rendered, base=self.base, width=self.width, height=self.height)
        return result

    def pulse(self, params):
        # Expire activations on a missed heartbeat. Selection is visual state.
        now = self.clock()
        if self.pending and now - self.pending[0] < .75 and self.status()["online"]:
            command = self.pending[1]
        else:
            command = None
        self.pending = None
        self.updated = now
        return dict(self.status(), command=command)

    def input(self, params):
        if (params.get("scene") != self.id or type(params.get("sequence")) is not int
                or params.get("sequence") != self.sequence):
            return dict(self.status(), accepted=False, reason="stale")
        op = params["action"]
        key = self.selected
        if op in ("click", "double"):
            x, y = params["x"], params["y"]
            if type(x) is not int or type(y) is not int:
                raise ValueError("invalid coordinates")
            key = next((k for k, (l, t, r, b), _, _ in reversed(self.icons)
                        if l <= x < r and t <= y < b), None)
        elif op in ("next", "previous", "down", "up"):
            steps = self.steps[key]
            key = steps[("next", "previous", "down", "up").index(op) % len(steps)]
        elif op == "clear":
            key = None
        elif op != "open":
            raise ValueError("unsupported input")
        if key != self.selected:
            self.rendered = self.render(key)
            self.pending = None
            self.selected = key
            self.revision += 1
        self.sequence += 1
        if op in ("open", "double"):
            if not key or not self.status()["online"] or self.pending:
                return dict(self.status(), accepted=False, reason="unavailable")
            self.pending = (self.clock(), key)
        return dict(self.status(), accepted=True)
