# SPDX-License-Identifier: AGPL-3.0-or-later
"""Mirror one Emacs frame to the private Lisp desktop and LDS services."""
import asyncio as a
from pathlib import Path
import sys

sys.path.insert(0, str(Path(__file__).resolve().parent))
from private import PrivateSession

DESKTOP = "org.lispm.desktop"
LDS = "org.lispm.lds"


async def run():
    # The editor already owns the worker kernel. Do not spawn another pool.
    hub = PrivateSession()
    await hub.start()
    reader = a.StreamReader(limit=128)
    transport, _ = await a.get_running_loop().connect_read_pipe(
        lambda: a.StreamReaderProtocol(reader), sys.stdin.buffer)
    try:
        await hub.launch("desktop")
        await hub.launch("lds")
        client = await hub.client()
        await client.call(DESKTOP, "session.attach", {"session": "org.lispm.emacs"})
        window = None
        while True:
            try:
                line = await a.wait_for(reader.readline(), 3)
            except a.TimeoutError:
                if any(p.returncode is not None for p in hub.children.values()):
                    raise RuntimeError("mirror service exited")
                continue
            if not line:
                break
            w, h, cw, ch = map(int, line.split())
            if not (16 <= w <= 8192 and 16 <= h <= 8192 and
                    1 <= cw <= 128 and 1 <= ch <= 128):
                raise ValueError("invalid frame dimensions")
            dims = dict(width=w, height=h, x=0, y=0)
            if window is None:
                result = await client.call(DESKTOP, "window.open", dict(
                    dims, app="org.lispm.emacs", title="LispM"))
                window = result["window"]["id"]
            else:
                result = await client.call(DESKTOP, "window.configure", dict(dims, id=window))
            frame = result["window"]
            await client.call(LDS, "session.attach", dict(
                display="emacs", width=frame["width"], height=frame["height"],
                cell_width=cw, cell_height=ch))
            ack = await client.call(LDS, "frame.present", dict(
                display="emacs", id="main", width=frame["width"],
                height=frame["height"], focused=True))
            print("frame", frame["width"], frame["height"], ack["revision"], flush=True)
        await client.close()
    finally:
        transport.close()
        await hub.close()


if __name__ == "__main__":
    a.run(run())
