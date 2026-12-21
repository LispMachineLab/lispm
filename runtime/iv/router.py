# SPDX-License-Identifier: AGPL-3.0-or-later
"""Compatibility entry point for the original RMR IV router.

The router implementation now lives in the Unified IPC broker
(runtime/ipc/broker.py).  This module keeps the old CLI and class name so
existing RMR IV tests and callers work unchanged.
"""
import asyncio as a
import os
import re
import socket
import sys
from pathlib import Path

ROOT = Path(__file__).resolve().parents[2]
if str(ROOT) not in sys.path:
    sys.path.insert(0, str(ROOT))

from runtime.ipc import protocol as P  # noqa: E402
from runtime.ipc.broker import Broker, DEFAULT_KERNEL, Router  # noqa: F401,E402

KERNEL = DEFAULT_KERNEL


class LegacyClient:  # kept for callers that imported it
    pass


async def main(channels):
    broker = Router()
    if not channels:
        reader = a.StreamReader(limit=P.MAX_LINE)
        loop = a.get_running_loop()
        await loop.connect_read_pipe(lambda: a.StreamReaderProtocol(reader), sys.stdin.buffer)
        trans, proto = await loop.connect_write_pipe(a.streams.FlowControlMixin, sys.stdout.buffer)
        pairs = [(os.getenv("LISPM_APPLICATION_ID", "org.lispm.monitor"), reader,
                  a.StreamWriter(trans, proto, None, loop))]
    else:
        if len(channels) > 8:
            raise ValueError("session limit")
        pairs = []
        for spec in channels:
            name, fd = spec.split("=", 1)
            stream = await a.open_connection(sock=socket.socket(fileno=int(fd)),
                                             limit=P.MAX_LINE)
            pairs.append((name, *stream))
    watch = a.create_task(broker.supervise())
    try:
        await a.gather(*(broker.serve(i, name, r, w)
                         for i, (name, r, w) in enumerate(pairs, 1)))
    finally:
        broker.stopping = True
        watch.cancel()
        await a.gather(watch, return_exceptions=True)


if __name__ == "__main__":
    a.run(main(sys.argv[1:]))
